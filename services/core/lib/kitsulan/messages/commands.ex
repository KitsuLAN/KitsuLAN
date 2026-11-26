defmodule Kitsulan.Messages.Commands do
  @moduledoc """
  Команды сообщений — их выполняет процесс гильдии (Р37), как и
  `Kitsulan.Guilds.Commands`: права из памяти, `pts` канала двигается без
  гонок. Каждое изменение — одна транзакция: сообщение, `pts`, запись в
  журнал изменений, прочитанное.

  События — для шлюза (Ш4.2): `{:message_created, сообщение, pts, люди}`,
  `{:message_updated, …}`, `{:messages_deleted, канал, id, pts}` и
  `{:read_states_changed, канал, пользователи}`.
  """

  import Ecto.Query

  alias Kitsulan.{Error, OfflineAction, Repo, Snowflake}
  alias Kitsulan.Guilds.{Permissions, State}
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.{Change, ChannelState, Mentions, Message, ReadStates, Revision}

  @max_content 4_000
  @max_delete 100
  # Р48: дальше старые версии вытесняются.
  @max_revisions 100

  def send(%State{} = state, actor, channel_id, attrs) do
    with :ok <- text_channel(state, channel_id),
         :ok <- require_channel(state, actor, channel_id, [:view_channel, :send_messages]),
         {:ok, content} <- check_content(attrs.content) do
      case by_nonce(actor, attrs.nonce) do
        %Message{channel_id: ^channel_id} = existing ->
          {:ok, %{message: existing, pts: existing.created_pts}, state, []}

        %Message{} ->
          {:error, Error.invalid("nonce", "nonce уже использован для другого канала")}

        nil ->
          with :ok <- slowmode(state, actor, channel_id),
               {:ok, result, state, events} <- create(state, actor, channel_id, content, attrs) do
            {:ok, result, remember_sent(state, actor, channel_id), events}
          end
      end
    end
  end

  # --- Медленный режим (Р44) ---

  defp slowmode(state, actor, channel_id) do
    interval = state.channels[channel_id].slowmode_ms
    mask = Permissions.in_channel(state, actor, channel_id)
    exempt = Permissions.has?(mask, :manage_messages) or Permissions.has?(mask, :manage_channels)
    now = System.monotonic_time(:millisecond)

    case Map.fetch(state.last_sent, {actor, channel_id}) do
      {:ok, at} when interval > 0 and not exempt and now - at < interval ->
        {:error,
         Error.new(:rate_limited, "медленный режим канала",
           retry_after_ms: interval - (now - at),
           rate_limit_scope: :channel,
           rate_limit_scope_id: channel_id
         )}

      _ ->
        :ok
    end
  end

  # Помнить нужно только каналы с медленным режимом; заодно забыть то, что
  # дольше любого режима.
  defp remember_sent(state, actor, channel_id) do
    if state.channels[channel_id].slowmode_ms > 0 do
      now = System.monotonic_time(:millisecond)
      horizon = 6 * 3_600_000

      last_sent =
        state.last_sent
        |> Map.reject(fn {_key, at} -> now - at > horizon end)
        |> Map.put({actor, channel_id}, now)

      %{state | last_sent: last_sent}
    else
      state
    end
  end

  def edit(%State{} = state, actor, channel_id, message_id, content, issued_at_ms) do
    with :ok <- require_channel(state, actor, channel_id, [:view_channel]),
         {:ok, message} <- fetch_message(channel_id, message_id),
         :ok <-
           if(message.author_id == actor,
             do: :ok,
             else: {:error, Error.new(:permission_denied, "править можно только своё")}
           ),
         {:ok, content} <- check_content(content) do
      issued = OfflineAction.issued_at(issued_at_ms)

      if message.edit_issued_at_ms > issued do
        # Офлайн-правка старше уже применённой (Р23).
        {:ok, %{message: message, pts: 0, applied: false}, state, []}
      else
        mentions = Mentions.parse(content, state, actor, channel_id)

        {:ok, {updated, pts}} =
          Repo.transaction(fn ->
            if content != message.content, do: keep_revision!(message)

            updated =
              message
              |> Ecto.Changeset.change(
                content: content,
                edited_at: DateTime.utc_now(),
                edit_issued_at_ms: issued,
                mention_user_ids: mentions.user_ids,
                mention_role_ids: mentions.role_ids,
                mention_everyone: mentions.everyone
              )
              |> Repo.update!()

            pts = bump_pts(channel_id, nil)
            record_change(channel_id, pts, :upsert, [updated.id])
            {updated, pts}
          end)

        people = people(state, [updated])

        {:ok, %{message: updated, pts: pts, applied: true}, state,
         [{:message_updated, updated, pts, people}]}
      end
    end
  end

  def delete(%State{} = state, actor, channel_id, message_ids) do
    message_ids = Enum.uniq(message_ids)

    with :ok <- require_channel(state, actor, channel_id, [:view_channel]),
         :ok <-
           if(length(message_ids) <= @max_delete,
             do: :ok,
             else: {:error, Error.invalid("message_ids", "не больше #{@max_delete} за раз")}
           ) do
      found =
        Repo.all(from m in Message, where: m.channel_id == ^channel_id and m.id in ^message_ids)

      may_manage =
        Permissions.has?(Permissions.in_channel(state, actor, channel_id), :manage_messages)

      cond do
        found == [] ->
          {:ok, 0, state, []}

        not may_manage and Enum.any?(found, &(&1.author_id != actor)) ->
          {:error,
           Error.new(:permission_denied, "удалять чужие сообщения — право manage_messages")}

        true ->
          ids = Enum.map(found, & &1.id)

          {:ok, pts} =
            Repo.transaction(fn ->
              Repo.delete_all(from m in Message, where: m.id in ^ids)

              last =
                Repo.one(from m in Message, where: m.channel_id == ^channel_id, select: max(m.id)) ||
                  0

              pts = bump_pts(channel_id, {:set, last})
              record_change(channel_id, pts, :delete, ids)
              pts
            end)

          {:ok, pts, state, [{:messages_deleted, channel_id, ids, pts}]}
      end
    end
  end

  # --- Создание ---

  defp create(state, actor, channel_id, content, attrs) do
    mentions = Mentions.parse(content, state, actor, channel_id)
    notified = Mentions.recipients(mentions, state, actor, channel_id)
    id = Snowflake.next_id()

    {:ok, {message, pts}} =
      Repo.transaction(fn ->
        pts = bump_pts(channel_id, {:set, id})

        message =
          Repo.insert!(%Message{
            id: id,
            channel_id: channel_id,
            guild_id: state.guild.id,
            author_id: actor,
            content: content,
            reply_to_id: reply_to(channel_id, attrs.reply_to_id),
            mention_user_ids: mentions.user_ids,
            mention_role_ids: mentions.role_ids,
            mention_everyone: mentions.everyone,
            nonce: attrs.nonce,
            created_pts: pts
          })

        record_change(channel_id, pts, :upsert, [id])
        ReadStates.mark_read!(actor, channel_id, id)
        ReadStates.add_mention!(notified, channel_id, state)
        {message, pts}
      end)

    events = [
      {:message_created, message, pts, people(state, [message])},
      {:read_states_changed, channel_id, [actor | notified]}
    ]

    {:ok, %{message: message, pts: pts}, state, events}
  end

  # --- История правок (Р42, Р48) ---

  # Прежний текст и когда он появился — создание или прошлая правка.
  defp keep_revision!(message) do
    Repo.insert!(%Revision{
      message_id: message.id,
      content: message.content,
      created_at: message.edited_at || message.inserted_at
    })

    # Сотая версия с конца — граница; всё старше уходит.
    boundary =
      Repo.one(
        from r in Revision,
          where: r.message_id == ^message.id,
          order_by: [desc: r.created_at],
          offset: ^(@max_revisions - 1),
          limit: 1,
          select: r.created_at
      )

    if boundary do
      Repo.delete_all(
        from r in Revision, where: r.message_id == ^message.id and r.created_at < ^boundary
      )
    end
  end

  # --- pts и журнал ---

  # Следующий pts канала; `{:set, id}` заодно ставит последнее сообщение.
  defp bump_pts(channel_id, last) do
    {on_conflict, initial_last} =
      case last do
        {:set, id} ->
          {from(s in ChannelState, update: [inc: [pts: 1], set: [last_message_id: ^id]]), id}

        nil ->
          {from(s in ChannelState, update: [inc: [pts: 1]]), 0}
      end

    {1, [%{pts: pts}]} =
      Repo.insert_all(
        ChannelState,
        [%{channel_id: channel_id, pts: 1, last_message_id: initial_last}],
        on_conflict: on_conflict,
        conflict_target: :channel_id,
        returning: [:pts]
      )

    pts
  end

  defp record_change(channel_id, pts, op, ids) do
    Repo.insert!(%Change{channel_id: channel_id, pts: pts, op: op, message_ids: ids})
  end

  # --- Проверки ---

  defp text_channel(state, channel_id) do
    case Map.get(state.channels, channel_id) do
      %{kind: :text} -> :ok
      %{} -> {:error, Error.invalid("channel_id", "писать можно только в текстовый канал")}
      nil -> {:error, Error.new(:not_found, "канал не найден")}
    end
  end

  def require_channel(state, actor, channel_id, permissions) do
    cond do
      not Map.has_key?(state.members, actor) ->
        {:error, Error.new(:not_found, "гильдия не найдена")}

      not Map.has_key?(state.channels, channel_id) ->
        {:error, Error.new(:not_found, "канал не найден")}

      true ->
        mask = Permissions.in_channel(state, actor, channel_id)

        case Enum.reject(permissions, &Permissions.has?(mask, &1)) do
          [] ->
            :ok

          [missing | _] ->
            {:error, Error.new(:permission_denied, "нет права #{missing} в канале")}
        end
    end
  end

  defp check_content(content) do
    content = String.trim(content || "")

    cond do
      content == "" ->
        {:error, Error.invalid("content", "пустое сообщение")}

      String.length(content) > @max_content ->
        {:error, Error.new(:limit_exceeded, "сообщение длиннее #{@max_content} символов")}

      true ->
        {:ok, content}
    end
  end

  defp by_nonce(_author, 0), do: nil

  defp by_nonce(author, nonce),
    do: Repo.one(from m in Message, where: m.author_id == ^author and m.nonce == ^nonce)

  defp fetch_message(channel_id, message_id) do
    case Repo.get(Message, message_id) do
      %Message{channel_id: ^channel_id} = message -> {:ok, message}
      _ -> {:error, Error.new(:not_found, "сообщение не найдено")}
    end
  end

  # Ответ только на сообщение того же канала; иначе — не ответ.
  defp reply_to(_channel_id, 0), do: nil

  defp reply_to(channel_id, id) do
    if Repo.exists?(from m in Message, where: m.id == ^id and m.channel_id == ^channel_id), do: id
  end

  @doc "Люди пачки сообщений (Р20): авторы, упомянутые, авторы ответов — и их участие в гильдии."
  def people(%State{} = state, messages) do
    reply_ids = messages |> Enum.map(& &1.reply_to_id) |> Enum.reject(&is_nil/1)

    replies =
      if reply_ids == [],
        do: %{},
        else: Repo.all(from m in Message, where: m.id in ^reply_ids) |> Map.new(&{&1.id, &1})

    reply_authors = replies |> Map.values() |> Enum.map(& &1.author_id)

    user_ids =
      (Enum.map(messages, & &1.author_id) ++
         Enum.flat_map(messages, & &1.mention_user_ids) ++ reply_authors)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    %{
      users: Repo.all(from u in User, where: u.id in ^user_ids),
      members: user_ids |> Enum.map(&state.members[&1]) |> Enum.reject(&is_nil/1),
      replies: replies
    }
  end
end
