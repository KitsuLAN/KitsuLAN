defmodule Kitsulan.Messages.Commands do
  @moduledoc """
  Команды сообщений гильдии — их выполняет процесс гильдии (Р37), как и
  `Kitsulan.Guilds.Commands`: права из памяти, `pts` канала двигается без
  гонок. Каждое изменение — одна транзакция: сообщение, `pts`, запись в
  журнал изменений, прочитанное. Хранение — общее с личными каналами
  (`Kitsulan.Messages.Store`); здесь — права, роли, упоминания, медленный
  режим.

  События — для шлюза (Ш4.2): `{:message_created, сообщение, pts, люди}`,
  `{:message_updated, …}`, `{:messages_deleted, канал, id, pts}`,
  `{:read_states_changed, канал, пользователи}`, а с Ш4в —
  `{:reaction_updated, изменение}` и `{:pin_updated, изменение}`.
  """

  alias Kitsulan.{Error, OfflineAction, Relationships, Repo}
  alias Kitsulan.Files.Holds
  alias Kitsulan.Guilds.{Permissions, State}
  alias Kitsulan.Messages.{Attachments, Embeds, Mentions, ReadStates, Store}

  def send(%State{} = state, actor, channel_id, attrs) do
    attachments = Map.get(attrs, :attachments, [])

    needed =
      if attachments == [],
        do: [:view_channel, :send_messages],
        else: [:view_channel, :send_messages, :attach_files]

    with :ok <- text_channel(state, channel_id),
         :ok <- require_channel(state, actor, channel_id, needed),
         {:ok, content} <- Store.check_content(attrs.content, actor, payload?(attrs)) do
      # Повтор отправки ловит таблица мутаций (Р89) или Idempotency-Key у HTTP;
      # nonce — только эхо автору: так его окно узнаёт своё ожидающее сообщение.
      with :ok <- slowmode(state, actor, channel_id),
           {:ok, result, state, events} <- create(state, actor, channel_id, content, attrs) do
        {:ok, result, remember_sent(state, actor, channel_id), events}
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
         {:ok, message} <- Store.fetch(channel_id, message_id),
         :ok <-
           if(message.author_id == actor,
             do: :ok,
             else: {:error, Error.new(:permission_denied, "править можно только своё")}
           ),
         {:ok, content} <- Store.check_content(content, actor) do
      issued = OfflineAction.issued_at(issued_at_ms)

      if message.edit_issued_at_ms > issued do
        # Офлайн-правка старше уже применённой (Р23).
        [message] = Store.with_reactions([message], actor)
        {:ok, %{message: message, pts: 0, applied: false}, state, []}
      else
        mentions = Mentions.parse(content, state, actor, channel_id)

        {:ok, {updated, pts}} =
          Repo.transaction(fn ->
            Store.update!(message, content, issued,
              mention_user_ids: mentions.user_ids,
              mention_role_ids: mentions.role_ids,
              mention_everyone: mentions.everyone
            )
          end)

        # Сводка реакций уходит с правкой; «сам» каждому — в рассылке.
        updated = Store.with_reactors(updated)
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
           if(length(message_ids) <= Store.max_delete(),
             do: :ok,
             else:
               {:error, Error.invalid("message_ids", "не больше #{Store.max_delete()} за раз")}
           ) do
      found = Store.found(channel_id, message_ids)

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

          # Ссылки на вложения снимаются той же транзакцией — через очередь (Р205).
          {:ok, pts} =
            Repo.transaction(fn ->
              Kitsulan.Files.release!(Enum.flat_map(found, &Store.files/1))
              Store.delete!(channel_id, ids)
            end)

          {:ok, pts, state, [{:messages_deleted, channel_id, ids, pts}]}
      end
    end
  end

  # --- Реакции и закрепы (Р75) ---

  def add_reaction(%State{} = state, actor, channel_id, message_id, emoji) do
    with :ok <-
           require_channel(state, actor, channel_id, [
             :view_channel,
             :read_history,
             :add_reactions
           ]),
         {:ok, change} <- Store.add_reaction(channel_id, message_id, actor, emoji),
         do: changed(state, :reaction_updated, change)
  end

  # Свою реакцию снять можно и без права ставить; чужую — с правом управлять сообщениями (Р294).
  def remove_reaction(%State{} = state, actor, channel_id, message_id, emoji, user_id) do
    {owner, permissions} =
      if user_id in [0, actor],
        do: {actor, [:view_channel]},
        else: {user_id, [:view_channel, :read_history, :manage_messages]}

    with :ok <- require_channel(state, actor, channel_id, permissions),
         {:ok, change} <- Store.remove_reaction(channel_id, message_id, owner, emoji),
         do: changed(state, :reaction_updated, change)
  end

  # Все реакции сообщения или все одним эмодзи — с правом управлять сообщениями (Р294).
  def clear_reactions(%State{} = state, actor, channel_id, message_id, emoji) do
    with :ok <-
           require_channel(state, actor, channel_id, [
             :view_channel,
             :read_history,
             :manage_messages
           ]),
         {:ok, change} <- Store.clear_reactions(channel_id, message_id, emoji),
         do: changed(state, :reactions_cleared, change)
  end

  def pin(%State{} = state, actor, channel_id, message_id) do
    with :ok <-
           require_channel(state, actor, channel_id, [:view_channel, :read_history, :pin_messages]),
         {:ok, change} <- Store.pin(channel_id, message_id, actor),
         do: changed(state, :pin_updated, change)
  end

  def unpin(%State{} = state, actor, channel_id, message_id) do
    with :ok <-
           require_channel(state, actor, channel_id, [:view_channel, :read_history, :pin_messages]),
         {:ok, change} <- Store.unpin(channel_id, message_id, actor),
         do: changed(state, :pin_updated, change)
  end

  # --- Превью ссылок (Ш6в) ---

  @doc "Свежие карточки от фоновой задачи (`Kitsulan.Messages.Embeds`): прав не нужно."
  def apply_embeds(%State{} = state, channel_id, message_id, content, fresh) do
    with {:ok, message} <- Store.fetch(channel_id, message_id),
         do: updated(state, Embeds.apply_fresh(message, content, fresh))
  end

  @doc "Убрать или вернуть превью (Р226): автору и с правом manage_messages."
  def suppress_embeds(%State{} = state, actor, channel_id, message_id, suppressed) do
    with :ok <- require_channel(state, actor, channel_id, [:view_channel]),
         {:ok, message} <- Store.fetch(channel_id, message_id),
         :ok <- author_or_manager(state, actor, message, "превью чужого — право manage_messages") do
      case Embeds.suppress(message, suppressed) do
        :unchanged -> current(state, message, actor)
        changed -> updated(state, changed)
      end
    end
  end

  @doc "Спойлер и описание вложения после отправки (Р290): автору и с правом manage_messages."
  def edit_attachment(%State{} = state, actor, channel_id, message_id, index, blake3, changes) do
    with :ok <- require_channel(state, actor, channel_id, [:view_channel]),
         {:ok, message} <- Store.fetch(channel_id, message_id),
         :ok <-
           author_or_manager(state, actor, message, "вложение чужого — право manage_messages") do
      case Attachments.edit(message, index, blake3, changes) do
        :unchanged -> current(state, message, actor)
        {:changed, _message, _pts} = changed -> updated(state, changed)
        {:error, _error} = error -> error
      end
    end
  end

  # Сообщение без правки текста меняет автор или тот, кто управляет сообщениями канала.
  defp author_or_manager(state, actor, message, text) do
    if message.author_id == actor or
         Permissions.has?(
           Permissions.in_channel(state, actor, message.channel_id),
           :manage_messages
         ),
       do: :ok,
       else: {:error, Error.new(:permission_denied, text)}
  end

  # Уже так: ответ — текущее сообщение, `pts` 0, без событий.
  defp current(state, message, actor) do
    [message] = Store.with_reactions([message], actor)
    {:ok, %{message: message, pts: 0}, state, []}
  end

  @doc """
  Закреп большого вложения на узле (Ш6г, Р229): узел уже закрепил или открепил копию, право
  администратора проверено; `until` — срок откреплённому файлу без своего.
  """
  def pin_attachment(%State{} = state, channel_id, message_id, hex, pinned, until) do
    with {:ok, message} <- Store.fetch(channel_id, message_id) do
      case Holds.set_pinned(message, hex, pinned, until) do
        :not_found -> {:error, Error.new(:not_found, "большого вложения нет")}
        :unchanged -> {:ok, %{message: Store.with_reactors(message), pts: 0}, state, []}
        changed -> updated(state, changed)
      end
    end
  end

  # Сообщение изменилось без правки текста (превью, закреп файла): `message_updated` с `pts`.
  defp updated(state, :unchanged), do: {:ok, %{message: nil, pts: 0}, state, []}

  defp updated(state, {:changed, message, pts}) do
    message = Store.with_reactors(message)

    {:ok, %{message: message, pts: pts}, state,
     [{:message_updated, message, pts, people(state, [message])}]}
  end

  # Ответ команды — `pts` изменения; повтор — 0 и без событий.
  defp changed(state, _kind, :unchanged), do: {:ok, 0, state, []}
  defp changed(state, kind, {:changed, change}), do: {:ok, change.pts, state, [{kind, change}]}

  # --- Создание ---

  defp create(state, actor, channel_id, content, attrs) do
    mentions = Mentions.parse(content, state, actor, channel_id)
    recipients = Mentions.recipients(mentions, state, actor, channel_id)

    # Заблокировавшим автора его упоминание не в счёт (Р49).
    notified = recipients -- Relationships.blockers_of(actor, recipients)

    {:ok, {message, pts}} =
      Repo.transaction(fn ->
        {message, pts} =
          Store.insert!(%{
            channel_id: channel_id,
            author_id: actor,
            content: content,
            reply_to_id: Store.reply_to(channel_id, attrs.reply_to_id),
            mention_user_ids: mentions.user_ids,
            mention_role_ids: mentions.role_ids,
            mention_everyone: mentions.everyone,
            nonce: attrs.nonce,
            attachments: Map.get(attrs, :attachments, []),
            stickers: Map.get(attrs, :stickers, [])
          })

        guild_id = state.guild.id
        Holds.record!(message, guild_id)
        ReadStates.mark_read!(guild_id, actor, channel_id, message.id)

        joined = Map.new(notified, &{&1, state.members[&1].joined_at})
        ReadStates.add_mention!(guild_id, joined, channel_id)
        {message, pts}
      end)

    events = [
      {:message_created, message, pts, people(state, [message])},
      {:read_states_changed, channel_id, [actor | notified]}
    ]

    {:ok, %{message: message, pts: pts}, state, events}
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

  @doc "Люди пачки сообщений (Р20): авторы, упомянутые, авторы ответов — и их участие в гильдии."
  def people(%State{} = state, messages) do
    replies = Store.replies(messages)
    user_ids = Store.user_ids(messages, replies)

    %{
      users: Store.users(user_ids),
      members: user_ids |> Enum.map(&state.members[&1]) |> Enum.reject(&is_nil/1),
      replies: replies
    }
  end

  # Со вложениями (Ш6а) или стикерами (Р292) текст не обязателен.
  defp payload?(attrs),
    do: Map.get(attrs, :attachments, []) != [] or Map.get(attrs, :stickers, []) != []
end
