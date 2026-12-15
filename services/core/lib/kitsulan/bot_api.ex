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

  def command(state, {uid, digest}, operation) do
    grant =
      Repo.one(
        from b in "application_bots",
          join: i in "guild_bots",
          on: i.application_id == b.application_id,
          where: b.bot_id == ^uid and b.token_hash == ^digest and i.guild_id == ^state.guild.id,
          select: %{send: i.send, history: i.history}
      )

    if grant && not State.banned?(state, uid),
      do: execute(state, uid, grant, operation),
      else: denied()
  end

  defp visible?(state, ch) do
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

  defp write(state, actor, cid, {:post, text}), do: Commands.bot_send(state, actor, cid, text)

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
