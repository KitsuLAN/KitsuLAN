defmodule Kitsulan.BotAPI do
  @moduledoc "Р414. Доступ установленного бота проверяет процесс сообщества на каждом запросе."
  import Ecto.Query
  alias Kitsulan.{Error, Messages, Repo}
  alias Kitsulan.Guilds.{Permissions, Server, State}
  alias Kitsulan.Messages.{Commands, Message, Store}

  def channels(actor, gid), do: Server.run(gid, {__MODULE__, :command, [actor, :channels]})

  def channel(actor, cid, operation) do
    case Messages.route(cid) do
      {:ok, gid} when gid > 0 ->
        Server.run(gid, {__MODULE__, :command, [actor, {cid, operation}]})

      _ ->
        missing()
    end
  end

  def snapshot(actor, gid), do: Server.run(gid, {__MODULE__, :command, [actor, :snapshot]})

  def live?(actor, gid, cid),
    do: Server.run(gid, {__MODULE__, :command, [actor, {:live, cid}]}) == {:ok, true}

  def command(state, {uid, digest}, operation) do
    grant =
      Repo.one(
        from b in subquery(Kitsulan.Bots.active_query(digest)),
          join: i in "guild_bots",
          on: i.application_id == b.application_id,
          where: b.bot_id == ^uid and i.guild_id == ^state.guild.id,
          select: %{send: i.send, history: i.history, live: i.live and b.requests_live}
      )

    if grant && not State.banned?(state, uid),
      do: execute(state, uid, grant, operation),
      else: denied()
  end

  def visible?(_, nil), do: false

  def visible?(state, ch) do
    ch.kind in [:text, :news] and
      Permissions.has?(Permissions.everyone_in_channel(state, ch), :view_channel)
  end

  defp execute(state, _, _, :channels) do
    result =
      state.channels
      |> Map.values()
      |> Enum.filter(&visible?(state, &1))
      |> Enum.sort_by(&{&1.position, &1.id})

    {:ok, result, state, []}
  end

  defp execute(state, actor, grant, :snapshot) do
    {:ok, channels, _, _} = execute(state, actor, grant, :channels)

    {:ok, %{id: state.guild.id, name: state.guild.name, channels: channels, live: grant.live},
     state, []}
  end

  defp execute(state, _, grant, {:live, cid}),
    do: {:ok, grant.live and visible?(state, state.channels[cid]), state, []}

  defp execute(state, actor, grant, {cid, op}) do
    channel = state.channels[cid]

    if channel && visible?(state, channel) do
      permissions = Permissions.everyone_in_channel(state, channel)

      case op do
        :show ->
          {:ok, channel, state, []}

        {:read, query} ->
          if grant.history and Permissions.has?(permissions, :read_history),
            do: read(state, cid, query),
            else: denied()

        _ ->
          if grant.send and Permissions.has?(permissions, :send_messages),
            do: write(state, actor, cid, op),
            else: denied()
      end
    else
      missing()
    end
  end

  defp read(state, cid, {:one, id}) do
    with {:ok, message} <- Store.fetch(cid, id), do: {:ok, message, state, []}
  end

  defp read(state, cid, {cursor, limit}) do
    q = from m in Message, where: m.channel_id == ^cid, limit: ^limit

    messages =
      case cursor do
        {:after, id} -> Repo.all(from m in q, where: m.id > ^id, order_by: m.id) |> Enum.reverse()
        {:before, id} -> Repo.all(from m in q, where: m.id < ^id, order_by: [desc: m.id])
        nil -> Repo.all(from m in q, order_by: [desc: m.id])
      end

    {:ok, messages, state, []}
  end

  defp write(state, actor, cid, {:post, text, _, false}),
    do: Commands.bot_send(state, actor, cid, text)

  # SDK могут повторить POST. Сохраняем только ID в одной транзакции с отправкой.
  defp write(state, actor, cid, {:post, text, nonce, true}) do
    alias Kitsulan.{Idempotency, Secret}

    key =
      Base.url_encode64(Secret.hash(["bot:", to_string(cid), ":", to_string(nonce)]),
        padding: false
      )

    case Repo.transaction(fn ->
           case Idempotency.claim(actor, key, "bot.post", Secret.hash(text)) do
             :claimed ->
               case Commands.bot_send(state, actor, cid, text) do
                 {:ok, m, _, _} = result ->
                   Idempotency.complete(actor, key, <<m.id::64>>)
                   result

                 {:error, error} ->
                   Repo.rollback(error)
               end

             {:replay, <<id::64>>} ->
               case Store.fetch(cid, id) do
                 {:ok, %{author_id: ^actor} = m} -> {:ok, m, state, []}
                 _ -> missing()
               end

             _ ->
               Repo.rollback(Error.invalid("nonce", "Номер отправки уже занят"))
           end
         end) do
      {:ok, result} -> result
      {:error, _} = error -> error
    end
  end

  defp write(state, actor, cid, {op, id, text}) do
    case Store.fetch(cid, id) do
      {:ok, %{author_id: ^actor, kind: :default} = message} ->
        case op do
          :edit -> Commands.bot_edit(state, actor, message, text)
          :delete -> Commands.delete_own(state, actor, cid, [id])
        end

      _ ->
        missing()
    end
  end

  defp missing, do: {:error, Error.new(:not_found, "Объект не найден")}
  defp denied, do: {:error, Error.new(:permission_denied, "У бота нет доступа")}
end
