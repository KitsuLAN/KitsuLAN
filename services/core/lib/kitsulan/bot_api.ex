defmodule Kitsulan.BotAPI do
  @moduledoc "Р414. Доступ установленного бота проверяет процесс сообщества на каждом запросе."
  import Ecto.Query
  alias Kitsulan.{Error, Messages, Repo}
  alias Kitsulan.Guilds.{Permissions, Server, State}
  alias Kitsulan.Messages.{Commands, Message, Store}

  alias Kitsulan.Threads.Thread

  def threads(actor, gid), do: Server.run(gid, {__MODULE__, :command, [actor, :threads]})
  def channels(actor, gid), do: Server.run(gid, {__MODULE__, :command, [actor, :channels]})

  def channel(actor, cid, operation) do
    case Messages.route(cid) do
      {:ok, gid} when gid > 0 ->
        Server.run(gid, {__MODULE__, :command, [actor, {cid, operation}]})

      {:ok, 0} ->
        Kitsulan.BotDirect.run(actor, cid, operation)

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

    if grant && not State.banned?(state, uid) do
      role = Enum.find(Map.values(state.roles), &(&1.bot_id == uid))
      execute(state, uid, Map.put(grant, :role, role), operation)
    else
      denied()
    end
  end

  # Старые установки до согласия на роль ограничены прежним набором каналов.
  defp access(_, _, nil), do: nil

  defp access(state, %{role: nil} = grant, %{kind: kind} = ch) when kind in [:text, :news] do
    mask = Permissions.everyone_in_channel(state, ch)

    if Permissions.has?(mask, :view_channel) do
      %{
        read: grant.history and Permissions.has?(mask, :read_history),
        send: grant.send and Permissions.has?(mask, :send_messages),
        attach: false,
        reply: false
      }
    end
  end

  defp access(state, %{role: %{} = role}, %{kind: kind} = ch)
       when kind in [:text, :news, :forum, :media] do
    mask = Permissions.bot_in_channel(state, ch, role)

    if Permissions.has?(mask, :view_channel) do
      %{
        read: Permissions.has?(mask, :read_history),
        send: Permissions.has?(mask, :send_messages),
        attach: Permissions.has?(mask, :attach_files),
        reply: Permissions.has?(mask, :send_messages_in_threads)
      }
    end
  end

  defp access(_, _, _), do: nil

  defp target(state, grant, cid, archive) do
    if ch = state.channels[cid] do
      if rights = access(state, grant, ch), do: {ch, rights}
    else
      if grant.role do
        thread = state.threads[cid] || (archive && Kitsulan.Threads.load(state.guild.id, cid))

        with %Thread{kind: k, deleted_at: nil} = t when k in [:public, :announcement] <- thread,
             %{} = rights <- access(state, grant, state.channels[t.parent_id]),
             true <- not t.archived or rights.read do
          {t, %{rights | send: rights.reply and not t.archived and not t.locked}}
        else
          _ -> nil
        end
      end
    end
  end

  def candidate?(state, cid) do
    ch =
      case state.threads[cid] do
        nil -> state.channels[cid]
        %Thread{kind: k, parent_id: pid} when k in [:public, :announcement] -> state.channels[pid]
        _ -> nil
      end

    ch != nil and ch.kind in [:text, :news, :forum, :media] and
      (Permissions.has?(Permissions.everyone_in_channel(state, ch), :view_channel) or
         Enum.any?(state.roles, fn {_, role} ->
           role.bot_id != nil and
             Permissions.has?(Permissions.bot_in_channel(state, ch, role), :view_channel)
         end))
  end

  defp active(state, grant) do
    state.threads
    |> Map.values()
    |> Enum.filter(&target(state, grant, &1.id, false))
    |> Enum.sort_by(&{&1.inserted_at |> DateTime.to_unix(:microsecond), &1.id}, :desc)
    |> Kitsulan.Threads.with_counts()
  end

  defp execute(state, _, grant, :channels) do
    result =
      state.channels
      |> Map.values()
      |> Enum.filter(&access(state, grant, &1))
      |> Enum.sort_by(&{&1.position, &1.id})

    {:ok, result, state, []}
  end

  defp execute(state, _, grant, :threads), do: {:ok, active(state, grant), state, []}

  defp execute(state, actor, grant, :snapshot) do
    {:ok, channels, _, _} = execute(state, actor, grant, :channels)

    {:ok,
     %{
       id: state.guild.id,
       name: state.guild.name,
       channels: channels,
       everyone: State.everyone(state).permissions,
       role: grant.role,
       threads: active(state, grant),
       live: grant.live
     }, state, []}
  end

  defp execute(state, _, grant, {:live, cid}) do
    {:ok, grant.live and not is_nil(target(state, grant, cid, false)), state, []}
  end

  defp execute(state, actor, grant, {cid, op}) do
    case target(state, grant, cid, true) do
      nil ->
        missing()

      {%Thread{} = t, _} when op == :show ->
        {:ok, Kitsulan.Threads.with_counts!(t), state, []}

      {ch, _} when op == :show ->
        {:ok, ch, state, []}

      {%Thread{}, _} when elem(op, 0) == :archive ->
        missing()

      {_, %{read: true}} when elem(op, 0) == :archive and not is_nil(grant.role) ->
        {:archive, before, limit} = op

        q =
          from t in Thread,
            where:
              t.parent_id == ^cid and t.guild_id == ^state.guild.id and
                t.archived and t.kind in [:public, :announcement] and is_nil(t.deleted_at),
            order_by: [desc: t.archived_at, desc: t.id],
            limit: ^(limit + 1)

        q = if before, do: from(t in q, where: t.archived_at < ^before), else: q
        {rows, rest} = Enum.split(Repo.all(q), limit)
        threads = rows |> Kitsulan.Threads.with_members() |> Kitsulan.Threads.with_counts()
        {:ok, {:archive, threads, rest != []}, state, []}

      {_, _} when elem(op, 0) == :archive ->
        denied()

      {%{kind: k}, _} when k in [:forum, :media] ->
        missing()

      {_, %{send: true, attach: true}} when elem(op, 0) == :upload ->
        target = {state.guild.id, grant.role.id}

        case elem(op, 1) do
          nil ->
            {:ok, target, state, []}

          mid ->
            case Store.fetch(cid, mid) do
              {:ok, %{author_id: ^actor, kind: :default}} -> {:ok, target, state, []}
              _ -> missing()
            end
        end

      {_, _} when elem(op, 0) == :upload ->
        denied()

      {_, rights} ->
        case op do
          {:read, query} ->
            if rights.read, do: read(state, cid, query), else: denied()

          _ ->
            files =
              case op do
                {:post, data, _, _} -> data.files
                {:edit, _, data} -> data.files
                _ -> []
              end

            cond do
              not rights.send ->
                denied()

              files == [] ->
                write(state, actor, cid, op)

              not rights.attach ->
                denied()

              true ->
                case write(state, actor, cid, op) do
                  {:ok, m, next, events} -> {:ok, {m, events != []}, next, events}
                  error -> error
                end
            end
        end
    end
  end

  def read(state, cid, {:one, id}) do
    with {:ok, message} <- Store.fetch(cid, id), do: {:ok, message, state, []}
  end

  def read(state, cid, {cursor, limit}) do
    q = from m in Message, where: m.channel_id == ^cid, limit: ^limit

    messages =
      case cursor do
        {:after, id} -> Repo.all(from m in q, where: m.id > ^id, order_by: m.id) |> Enum.reverse()
        {:before, id} -> Repo.all(from m in q, where: m.id < ^id, order_by: [desc: m.id])
        nil -> Repo.all(from m in q, order_by: [desc: m.id])
      end

    {:ok, messages, state, []}
  end

  defp write(state, actor, cid, {:post, _, _, _} = op),
    do: post(state, actor, cid, op, &Commands.bot_send/4)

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

  def post(state, actor, cid, {:post, text, _, false}, send_message),
    do: send_message.(state, actor, cid, text)

  # SDK могут повторить POST. Сохраняем только ID в одной транзакции с отправкой.
  def post(state, actor, cid, {:post, text, nonce, true}, send_message) do
    alias Kitsulan.{Idempotency, Secret}

    key =
      Base.url_encode64(Secret.hash(["bot:", to_string(cid), ":", to_string(nonce)]),
        padding: false
      )

    case Repo.transaction(fn ->
           case Idempotency.claim(actor, key, "bot.post", Kitsulan.BotMedia.fingerprint(text)) do
             :claimed when is_map_key(text, :replay_only) ->
               Repo.rollback(Error.invalid("attachments", "Загрузка недоступна"))

             :claimed ->
               case send_message.(state, actor, cid, text) do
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

  defp missing, do: {:error, Error.new(:not_found, "Объект не найден")}
  defp denied, do: {:error, Error.new(:permission_denied, "У бота нет доступа")}
end
