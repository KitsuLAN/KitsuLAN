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
  `{:read_states_changed, канал, %{пользователь => готовое прочитанное}}` (Р311 шаг 4,
  `t:Kitsulan.Messages.ReadStates.mark/0`), а с Ш4в —
  `{:reaction_updated, изменение}` и `{:pin_updated, изменение}`.
  """

  import Ecto.Query, only: [from: 2]

  alias Kitsulan.{Error, Files, Instance, OfflineAction, Repo}
  alias Kitsulan.Files.Holds
  alias Kitsulan.Guilds.{Permissions, State, Timeouts, Verification}
  alias Kitsulan.Messages.{Attachments, Embeds, Mentions, ReadStates, Store, Torrents}
  alias Kitsulan.News.Commands, as: NewsCommands
  alias Kitsulan.News.Delivery
  alias Kitsulan.Threads.Commands, as: ThreadCommands

  def send(%State{} = state, actor, channel_id, attrs) do
    attachments = Map.get(attrs, :attachments, [])

    needed =
      if attachments == [],
        do: [:view_channel, :send_messages],
        else: [:view_channel, :send_messages, :attach_files]

    with :ok <- chat_channel(state, actor, channel_id),
         :ok <- require_channel(state, actor, channel_id, needed),
         :ok <- check_reply(state, actor, channel_id, attrs[:reply_to_id]),
         :ok <- Verification.check(state, actor),
         {:ok, content} <- Store.check_content(attrs.content, actor, payload?(attrs)) do
      # Повтор отправки ловит таблица мутаций (Р89) или Idempotency-Key у HTTP;
      # nonce — только эхо автору: так его окно узнаёт своё ожидающее сообщение.
      # Ветка (Р360): сообщение достаёт её из архива, написавший — её участник.
      with :ok <- slowmode(state, actor, channel_id),
           {:ok, state, woke} <- ThreadCommands.wake(state, actor, channel_id),
           {:ok, result, state, events} <- create(state, actor, channel_id, content, attrs) do
        {state, joined} = ThreadCommands.sent(state, actor, channel_id)
        {:ok, result, remember_sent(state, actor, channel_id), woke ++ events ++ joined}
      end
    end
  end

  # Р422. Модератор публикует цитату от своего имени без повторных уведомлений.
  def keep_broadcast_line(state, actor, channel_id, text) do
    with :ok <- require_channel(state, actor, channel_id, [:view_channel, :send_messages]),
         :ok <- Verification.check(state, actor),
         :ok <- slowmode(state, actor, channel_id),
         {:ok, content} <- Store.check_content(text, actor) do
      sent =
        Store.send!(
          %{channel_id: channel_id, author_id: actor, content: content, nonce: 0},
          state.guild.id
        )

      events = [{:message_created, sent.message, sent.pts, people(state, [sent.message])}]
      {:ok, remember_sent(state, actor, channel_id), events}
    end
  end

  # Р414. Вызов только из BotAPI после проверки установки и прав канала.
  # Без уведомлений, ссылок на другие сообщения и прав участника.
  def bot_send(state, actor, channel_id, data) do
    with :ok <- slowmode(state, actor, channel_id),
         {:ok, content, plan} <- Kitsulan.BotMedia.plan(state, channel_id, actor, data, nil) do
      bot_transaction(fn ->
        Kitsulan.BotUploads.consume!(Map.get(data, :tickets, []))
        candidate = Kitsulan.Snowflake.next_id()

        case Repo.query!("SELECT * FROM post_bot_message($1,$2,$3,$4)", [
               channel_id,
               candidate,
               content,
               actor
             ]).rows do
          [] ->
            {:error, Error.new(:permission_denied, "У бота нет доступа")}

          [[id, pts]] ->
            if id != candidate, do: Kitsulan.Snowflake.advance_past(id)
            {:ok, message} = Store.fetch(channel_id, id)

            message = Kitsulan.BotMedia.apply!(message, plan)

            {:ok, message, remember_sent(state, actor, channel_id),
             [{:message_created, message, pts, people(state, [message])}]}
        end
      end)
    end
  end

  defp bot_transaction(fun) do
    if Repo.in_transaction?() do
      fun.()
    else
      case Repo.transaction(fun) do
        {:ok, result} -> result
        {:error, _} = error -> error
      end
    end
  end

  def bot_edit(state, actor, message, data) do
    with {:ok, content, plan} <-
           Kitsulan.BotMedia.plan(state, message.channel_id, actor, data, message),
         {:ok, state} <- NewsCommands.count_edit(state, message) do
      bot_transaction(fn ->
        Kitsulan.BotUploads.consume!(Map.get(data, :tickets, []))
        {updated, pts} = Store.update!(message, content, System.system_time(:millisecond))
        updated = Kitsulan.BotMedia.apply!(updated, plan) |> Store.with_reactors()
        if message.published_at, do: Delivery.kick()
        {:ok, updated, state, [{:message_updated, updated, pts, people(state, [updated])}]}
      end)
    end
  end

  # --- Медленный режим (Р44) ---

  defp slowmode(state, actor, channel_id) do
    interval = slowmode_ms(state, channel_id)
    mask = Permissions.in_channel(state, actor, channel_id)
    exempt = Permissions.has?(mask, :manage_messages) or Permissions.has?(mask, :manage_channels)
    now = System.monotonic_time(:millisecond)

    case Map.fetch(state.last_sent, {actor, channel_id}) do
      {:ok, at} when interval > 0 and not exempt and now - at < interval ->
        {:error,
         Error.new(:rate_limited, "медленный режим канала",
           reason: :slowmode,
           retry_after_ms: interval - (now - at),
           rate_limit_scope: :channel,
           rate_limit_scope_id: channel_id
         )}

      _ ->
        :ok
    end
  end

  # Медленный режим канала или ветки (Р360) — у ветки свой.
  defp slowmode_ms(state, channel_id) do
    case Map.fetch(state.threads, channel_id) do
      {:ok, thread} -> thread.slowmode_ms
      :error -> state.channels[channel_id].slowmode_ms
    end
  end

  # Помнить нужно только каналы с медленным режимом; заодно забыть то, что
  # дольше любого режима.
  defp remember_sent(state, actor, channel_id) do
    if slowmode_ms(state, channel_id) > 0 do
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
         :ok <-
           Kitsulan.Messages.History.check(
             Kitsulan.Messages.History.live_floor(state, actor, channel_id),
             message_id
           ),
         :ok <- communicates(state, actor),
         :ok <- ThreadCommands.writable(state, actor, channel_id),
         {:ok, message} <- Store.fetch(channel_id, message_id),
         :ok <- not_release(message, "версия релиза не правится"),
         :ok <- not_system(message),
         :ok <- Store.not_forward(message),
         :ok <-
           if(message.author_id == actor,
             do: :ok,
             else: {:error, Error.new(:permission_denied, "править можно только своё")}
           ),
         {:ok, content} <- Store.check_content(content, actor, Store.payload?(message)) do
      issued = OfflineAction.issued_at(issued_at_ms)

      if Kitsulan.Time.after?(message.edit_issued_at, Kitsulan.Time.from_ms(issued)) do
        # Офлайн-правка старше уже применённой (Р23).
        [message] = Store.with_reactions([message], actor)
        {:ok, %{message: message, pts: 0, applied: false}, state, []}
      else
        # Опубликованное (Р359) правят не чаще предела; копии догоняют правку сразу.
        with {:ok, state} <- NewsCommands.count_edit(state, message) do
          edit_applied(state, actor, channel_id, message, content, issued)
        end
      end
    end
  end

  defp edit_applied(state, actor, channel_id, message, content, issued) do
    mentions = Mentions.parse(content, state, actor, channel_id)

    torrents =
      Torrents.edited(message.torrents, content, share_torrents?(state, actor, channel_id))

    {updated, pts} =
      Store.update!(message, content, issued,
        mention_user_ids: mentions.user_ids,
        mention_role_ids: mentions.role_ids,
        mention_everyone: mentions.everyone,
        torrents: torrents,
        namespace: Files.namespace(state.guild.id, channel_id)
      )

    # Сводка реакций уходит с правкой; «сам» каждому — в рассылке.
    updated = Store.with_reactors(updated)
    people = people(state, [updated])
    if message.published_at, do: Delivery.kick()

    {:ok, %{message: updated, pts: pts, applied: true, replies: people.replies}, state,
     [{:message_updated, updated, pts, people}] ++
       if(updated.content == "", do: visit_removals(state, channel_id, [message]), else: [])}
  end

  @doc """
  Удаление сообщений при бане (паритет 2.2, `Kitsulan.Messages.Purges`): до `Store.max_delete/0` сообщений
  автора в канале или ветке, записанных с момента `since` (`since_id` — id этого момента, для индекса), без
  проверки прав — их проверил бан; `actor` — кто забанил (журнал действий, Р363). Версии релиза
  (Р307) не трогает: их снимают с публикации. Ответ — сколько удалено; меньше пачки — больше нет.
  """
  def purge_author(%State{} = state, channel_id, author_id, {since_id, since}, _actor) do
    found =
      Repo.all(
        from m in Kitsulan.Messages.Message,
          where: m.channel_id == ^channel_id and m.author_id == ^author_id and m.id >= ^since_id,
          where: m.inserted_at >= ^since and m.kind != ^:release,
          order_by: m.id,
          limit: ^Store.max_delete(),
          select: %{
            id: m.id,
            published_at: m.published_at,
            inserted_at: m.inserted_at,
            has_text: m.content != ""
          }
      )

    case found do
      [] ->
        {:ok, 0, state, []}

      found ->
        ids = Enum.map(found, & &1.id)
        pts = Store.delete!(channel_id, ids)
        if Enum.any?(found, & &1.published_at), do: Delivery.kick()
        {:ok, length(ids), state, deleted_events(state, channel_id, found, pts)}
    end
  end

  # Из панели администратора инстанса (Р365): права сообщества не нужны; ветка в архиве — тоже.
  def admin_delete(%State{} = state, channel_id, message_id) do
    case Store.found(channel_id, [message_id]) do
      [] ->
        {:ok, 0, state, []}

      [%{kind: :release}] ->
        {:error,
         Error.new(
           :failed_precondition,
           "версия релиза не удаляется — снимите релиз с публикации",
           reason: :release_message_locked
         )}

      [message] ->
        pts = Store.delete!(channel_id, [message.id])
        if message.published_at, do: Delivery.kick()
        {:ok, 1, state, deleted_events(state, channel_id, [message], pts)}
    end
  end

  # В очереди уже есть снимок. Повторно проверяем авторство, даже после выхода.
  def delete_own(state, actor, channel_id, ids) do
    found =
      Store.found(channel_id, ids)
      |> Enum.filter(&(&1.author_id == actor and &1.kind == :default))

    remove_batch(state, channel_id, found, 0)
  end

  def clear(state, actor, channel_id, limit, before, pins) do
    with :ok <-
           require_channel(state, actor, channel_id, [
             :view_channel,
             :read_history,
             :manage_messages
           ]) do
      {page, next} = Kitsulan.Messages.Bulk.page(channel_id, limit, before)
      found = Enum.filter(page, &(&1.kind != :release and (pins or is_nil(&1.pinned_at))))
      remove_batch(state, channel_id, found, next)
    end
  end

  # После удаления в базе нет ни исходного времени, ни признака текста.
  # Обычный список ID получают участники. Для гостей сохраняем только
  # метаданные текстовых строк до удаления, без содержимого.
  defp deleted_events(state, channel, found, pts) do
    [
      {:messages_deleted, channel, Enum.map(found, & &1.id), pts}
      | visit_removals(state, channel, found)
    ]
  end

  defp visit_removals(%{guild: %{visits_enabled: true}}, channel, found) do
    rows =
      for m <- found,
          Map.get(m, :has_text, Map.get(m, :content, "") != ""),
          do: {m.id, m.inserted_at}

    if rows == [], do: [], else: [{:visit_removed, channel, rows}]
  end

  defp visit_removals(_, _, _), do: []

  defp remove_batch(state, channel_id, found, next) do
    ids = Enum.map(found, & &1.id)

    events =
      if ids == [] do
        []
      else
        pts = Store.delete!(channel_id, ids)
        if Enum.any?(found, & &1.published_at), do: Delivery.kick()
        deleted_events(state, channel_id, found, pts)
      end

    {:ok, %{deleted_count: length(ids), next_before_id: next}, state, events}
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

        # Версию релиза (Р307) убирает снятие релиза с публикации: файлы держит релиз, не сообщение.
        Enum.any?(found, &(&1.kind == :release)) ->
          {:error,
           Error.new(
             :failed_precondition,
             "версия релиза не удаляется — снимите релиз с публикации",
             reason: :release_message_locked
           )}

        not may_manage and Enum.any?(found, &(&1.author_id != actor)) ->
          {:error,
           Error.new(:permission_denied, "удалять чужие сообщения — право manage_messages")}

        true ->
          ids = Enum.map(found, & &1.id)

          # Ссылки на вложения и картинки превью снимает та же функция — через очередь (Р205); копии
          # опубликованного (Р359) получают пометку — тоже через очередь.
          pts = Store.delete!(channel_id, ids)
          if Enum.any?(found, & &1.published_at), do: Delivery.kick()

          {:ok, pts, state, deleted_events(state, channel_id, found, pts)}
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
         :ok <- ThreadCommands.writable(state, actor, channel_id),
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
         :ok <- ThreadCommands.writable(state, actor, channel_id),
         {:ok, change} <- Store.pin(channel_id, message_id, actor),
         do: changed(state, :pin_updated, change)
  end

  def unpin(%State{} = state, actor, channel_id, message_id) do
    with :ok <-
           require_channel(state, actor, channel_id, [:view_channel, :read_history, :pin_messages]),
         :ok <- ThreadCommands.writable(state, actor, channel_id),
         {:ok, change} <- Store.unpin(channel_id, message_id, actor),
         do: changed(state, :pin_updated, change)
  end

  # --- Превью ссылок (Ш6в) ---

  @doc "Свежие карточки от фоновой задачи (`Kitsulan.Messages.Embeds`): прав не нужно."
  def apply_embeds(%State{} = state, channel_id, message_id, content, fresh, checks) do
    with {:ok, message} <- Store.fetch(channel_id, message_id) do
      {keys, cards} = Enum.unzip(fresh)

      {[], checked} =
        Kitsulan.Guilds.MediaFilter.apply_checks(
          state,
          channel_id,
          message.author_id,
          [],
          cards,
          checks
        )

      updated(state, Embeds.apply_fresh(message, content, Map.new(Enum.zip(keys, checked))))
    end
  end

  @doc "Убрать или вернуть превью (Р226): автору и с правом manage_messages."
  def suppress_embeds(%State{} = state, actor, channel_id, message_id, suppressed) do
    with :ok <- require_channel(state, actor, channel_id, [:view_channel]),
         :ok <-
           Kitsulan.Messages.History.check(
             Kitsulan.Messages.History.live_floor(state, actor, channel_id),
             message_id
           ),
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
         :ok <-
           Kitsulan.Messages.History.check(
             Kitsulan.Messages.History.live_floor(state, actor, channel_id),
             message_id
           ),
         :ok <- communicates(state, actor),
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

  @doc "Убрать вложение (Р352): только автору; без вложения сообщение пусто — удаляется целиком."
  def delete_attachment(%State{} = state, actor, channel_id, message_id, index, blake3) do
    with :ok <- require_channel(state, actor, channel_id, [:view_channel]),
         :ok <-
           Kitsulan.Messages.History.check(
             Kitsulan.Messages.History.live_floor(state, actor, channel_id),
             message_id
           ),
         :ok <- communicates(state, actor),
         {:ok, message} <- Store.fetch(channel_id, message_id),
         :ok <- not_release(message, "версия релиза не правится"),
         :ok <-
           if(message.author_id == actor,
             do: :ok,
             else: {:error, Error.new(:permission_denied, "убрать вложение может только автор")}
           ),
         {:ok, state} <- NewsCommands.count_edit(state, message) do
      result =
        case Attachments.remove(message, index, blake3) do
          {:removed, message, pts} ->
            {:ok, result, state, events} = updated(state, {:changed, message, pts})
            {:ok, Map.put(result, :deleted, false), state, events}

          {:deleted, _id, pts} ->
            {:ok, %{message: nil, pts: pts, deleted: true}, state,
             deleted_events(state, channel_id, [message], pts)}

          {:error, _error} = error ->
            error
        end

      # Копии опубликованного (Р359) догоняют сразу.
      if message.published_at, do: Delivery.kick()
      result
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

  @doc "Первое сообщение поста. Права и медленный режим проверены на родительском канале."
  def forum_starter(state, actor, thread_id, attrs) do
    with :ok <- Verification.check(state, actor),
         {:ok, content} <- Store.check_content(attrs.content, actor, payload?(attrs)) do
      create(state, actor, thread_id, content, attrs, thread_id)
    end
  end

  defp create(state, actor, channel_id, content, attrs, starter_id \\ nil) do
    mentions =
      Mentions.parse(content, state, actor, channel_id)
      |> Mentions.include_reply(state, actor, channel_id, attrs)

    # В ветке (Р360) упомянутые становятся её участниками — до счёта упоминаний.
    {state, joined, capped} = ThreadCommands.mentioned(state, actor, channel_id, mentions)
    recipients = Mentions.recipients(mentions, state, actor, channel_id)
    forward = Map.get(attrs, :forward)

    {attachments, cards} =
      Kitsulan.Guilds.MediaFilter.apply_checks(
        state,
        channel_id,
        actor,
        Map.get(attrs, :attachments, []),
        (forward && forward["embeds"]) || [],
        Map.get(attrs, :checks, %{})
      )

    forward = if forward, do: Map.put(forward, "embeds", cards)

    # Заблокировавшим автора его упоминание не в счёт (Р49) — это отсеивает функция отправки.
    sent =
      Store.send!(
        %{
          channel_id: channel_id,
          author_id: actor,
          content: content,
          starter_id: starter_id,
          reply_to_id: attrs.reply_to_id,
          mention_user_ids: mentions.user_ids,
          mention_role_ids: mentions.role_ids,
          mention_everyone: mentions.everyone,
          nonce: attrs.nonce,
          attachments: attachments,
          stickers: Map.get(attrs, :stickers, []),
          notification_nsfw: Map.get(attrs, :notification_nsfw, false),
          forward: forward,
          torrents: torrents(state, actor, channel_id, content, attrs)
        },
        state.guild.id,
        Map.new(recipients, &{&1, state.members[&1]})
      )

    message = if capped, do: Store.mark_thread_roles_capped!(sent.message), else: sent.message
    sent = %{sent | message: message}
    people = people(state, [sent.message], sent.replies)

    events = [
      {:message_created, sent.message, sent.pts, people},
      {:read_states_changed, channel_id,
       Map.put(sent.notified, actor, ReadStates.read_up_to(sent.message.id))}
    ]

    # Превью ответа — и событию, и ответу команды: второй раз его не читают.
    {:ok, %{message: sent.message, pts: sent.pts, replies: people.replies}, state,
     joined ++ events}
  end

  # --- Трекер сообщества (Р357) ---

  # Торренты нового сообщения: у пересылки их нет; без включённого трекера или права автора — тоже.
  defp torrents(state, actor, channel_id, content, attrs) do
    case Map.get(attrs, :forward) do
      nil ->
        candidates = Torrents.collect(Map.get(attrs, :attachments, []), content)

        if candidates != [] and share_torrents?(state, actor, channel_id),
          do: candidates,
          else: []

      _forward ->
        []
    end
  end

  defp share_torrents?(state, actor, channel_id) do
    Instance.torrent_tracker?() and
      Permissions.has?(Permissions.in_channel(state, actor, channel_id), :share_torrents)
  end

  # --- Поиск (Р309) ---

  @doc """
  Каналы сообщества, где человек ищет (`Kitsulan.Messages.Search`): с сообщениями, читаемые
  (`view_channel` и `read_history`); каналы 18+ (и всё сообщество 18+, Р364) — только при `nsfw`.
  """
  def searchable_channels(state, actor, nsfw),
    do: Map.keys(searchable_windows(state, actor, nsfw))

  def searchable_windows(%State{} = state, actor, nsfw) do
    windows =
      for {id, channel} <- state.channels,
          Kitsulan.Guilds.Channel.messages?(channel.kind),
          nsfw or not Kitsulan.Guilds.Mature.adult?(state.guild, channel),
          {:ok, first} <- [Kitsulan.Messages.History.in_channel(state, actor, id)],
          into: %{},
          do: {id, first}

    # И ветки этих каналов (Р360), как у Fluxer: публичные, свои приватные, модератору — все.
    Enum.reduce(
      ThreadCommands.searchable_parents(state, actor, Map.keys(windows)),
      windows,
      fn {id, parent}, acc ->
        Map.put(acc, id, Map.fetch!(windows, parent))
      end
    )
  end

  # --- Релизы (Р307) ---

  @doc """
  Канал «Релизы», и у человека есть право публиковать: для паспорта загрузки, публикации и снятия
  (`Kitsulan.Releases`).
  """
  def releases_channel(state, actor, channel_id) do
    case Map.get(state.channels, channel_id) do
      %{kind: :releases} ->
        require_channel(state, actor, channel_id, [:view_channel, :publish_files])

      %{} ->
        {:error, Error.invalid("channel_id", "публикуют только в канале «Релизы»")}

      nil ->
        {:error, Error.new(:not_found, "канал не найден")}
    end
  end

  @doc """
  Версия релиза опубликована (`Kitsulan.Releases.publish/3`): сообщение-версия, учёт файлов версии и
  релиза; прежняя версия — сменена. Узел уже держит файлы и указатель; права проверены снова — между
  проверкой и записью их могли снять.
  """
  def publish_release(%State{} = state, actor, channel_id, release, files) do
    with :ok <- releases_channel(state, actor, channel_id) do
      guild_id = state.guild.id

      {:ok, {message, pts, previous}} =
        Repo.transaction(fn ->
          %{message: message, pts: pts} =
            Store.send!(
              %{
                channel_id: channel_id,
                author_id: actor,
                content: "",
                kind: :release,
                release: release
              },
              guild_id
            )

          previous = Kitsulan.Releases.record_version!(guild_id, channel_id, message, files)
          {message, pts, supersede!(channel_id, previous)}
        end)

      updated =
        case previous do
          {old, old_pts} ->
            old = Store.with_reactors(old)
            [{:message_updated, old, old_pts, people(state, [old])}]

          nil ->
            []
        end

      {:ok, %{message: message, pts: pts}, state,
       [{:message_created, message, pts, people(state, [message])}] ++
         updated ++
         [{:read_states_changed, channel_id, %{actor => ReadStates.read_up_to(message.id)}}]}
    end
  end

  @doc """
  Релиз снят с публикации (`Kitsulan.Releases.withdraw/3`): у всех его сообщений-версий —
  `withdrawn`, ссылки на файлы всех версий — в очередь снятия. Право проверено вызывающим.
  """
  def withdraw_release(%State{} = state, channel_id, name) do
    {:ok, changed} =
      Repo.transaction(fn ->
        Kitsulan.Releases.forget_files!(state.guild.id, name)

        for message <- Store.releases(channel_id, name), message.release["withdrawn"] != true do
          Store.set_release!(message, Map.put(message.release, "withdrawn", true))
        end
      end)

    events =
      for {message, pts} <- changed do
        message = Store.with_reactors(message)
        {:message_updated, message, pts, people(state, [message])}
      end

    pts = changed |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)
    {:ok, pts, state, events}
  end

  # Прежнюю версию сменила новая: отметка в её сообщении.
  defp supersede!(_channel_id, nil), do: nil

  defp supersede!(channel_id, message_id) do
    case Store.fetch(channel_id, message_id) do
      {:ok, %{kind: :release, release: release} = old} ->
        if release["superseded"] == true,
          do: nil,
          else: Store.set_release!(old, Map.put(release, "superseded", true))

      _ ->
        nil
    end
  end

  # Запрещает состояние сообщения, а не права: даже администратор не правит версию релиза (Р307).
  defp not_release(%{kind: :release}, text),
    do: {:error, Error.new(:failed_precondition, text, reason: :release_message_locked)}

  defp not_release(_message, _text), do: :ok

  # --- Проверки ---

  # Текстовый канал, чат голосового (Р353) и активная ветка (Р360); в заблокированной ветке пишут
  # модераторы веток.
  defp chat_channel(state, actor, channel_id) do
    case Map.get(state.channels, channel_id) || Map.get(state.threads, channel_id) do
      %Kitsulan.Threads.Thread{locked: true} = thread ->
        if Permissions.has?(
             Permissions.in_channel(state, actor, thread.parent_id),
             :manage_threads
           ),
           do: :ok,
           else:
             {:error,
              Error.new(:failed_precondition, "ветка заблокирована", reason: :thread_locked)}

      %Kitsulan.Threads.Thread{} ->
        :ok

      nil ->
        {:error, Error.new(:not_found, "канал не найден")}

      channel ->
        if Kitsulan.Guilds.Channel.chat?(channel.kind),
          do: :ok,
          else:
            {:error,
             Error.invalid("channel_id", "писать можно только в текстовый и голосовой канал")}
    end
  end

  def require_channel(state, actor, channel_id, permissions) do
    cond do
      not Map.has_key?(state.members, actor) ->
        {:error, Error.new(:not_found, "гильдия не найдена")}

      not Map.has_key?(state.channels, channel_id) and not Map.has_key?(state.threads, channel_id) ->
        {:error, Error.new(:not_found, "канал не найден")}

      true ->
        mask = Permissions.in_channel(state, actor, channel_id)

        case Enum.reject(permissions, &Permissions.has?(mask, &1)) do
          [] ->
            :ok

          [missing | _] ->
            cond do
              missing in Permissions.timeout_masked() and Permissions.timed_out?(state, actor) ->
                {:error, Timeouts.error(state.members[actor].timeout_until_ms)}

              Permissions.second_factor_masked?(state, actor, missing) ->
                {:error, Kitsulan.Guilds.TwoFactor.error()}

              true ->
                {:error, Error.new(:permission_denied, "нет права #{missing} в канале")}
            end
        end
    end
  end

  # Системные сообщения — подписка канала, ветки, «участник вошёл» (Р359, Р360, Р364) — не правятся: текста у них
  # нет, автор лишь повод.
  defp not_system(%{kind: kind}) when kind in [:default, :release], do: :ok

  defp not_system(_message),
    do: {:error, Error.new(:permission_denied, "системное сообщение не правится")}

  @doc """
  «Участник вошёл» (паритет 2.3, Р364) — в системный канал, если он есть и сообщения о входе не выключены.
  `state` — уже с новым участником; ответ — события сообщения. Вызывает вступление в своей транзакции.
  """
  def join_notice(%State{guild: guild} = state, user_id) do
    channel_id = guild.system_channel_id

    if channel_id && not guild.suppress_join_notices && Map.has_key?(state.channels, channel_id) do
      %{message: message, pts: pts} = Store.add_join_notice!(channel_id, guild.id, user_id)

      [
        {:message_created, message, pts, people(state, [message])},
        {:read_states_changed, channel_id, %{user_id => ReadStates.read_up_to(message.id)}}
      ]
    else
      []
    end
  end

  @doc "Под тайм-аутом (паритет 2.2) своё не правят — как у Fluxer."
  def communicates(state, actor) do
    if Permissions.timed_out?(state, actor),
      do: {:error, Timeouts.error(state.members[actor].timeout_until_ms)},
      else: :ok
  end

  @doc "Люди пачки сообщений (Р20): авторы, упомянутые, авторы ответов — и их участие в гильдии."
  def people(%State{} = state, messages, replies \\ nil) do
    replies = replies || Store.replies(messages)
    user_ids = Store.user_ids(messages, replies)

    %{
      users: Store.users(user_ids),
      members: user_ids |> Enum.map(&state.members[&1]) |> Enum.reject(&is_nil/1),
      replies: replies
    }
  end

  # Со вложениями (Ш6а), стикерами (Р292) и у пересылки (Р351) текст не обязателен.
  defp check_reply(_, _, _, id) when id in [nil, 0], do: :ok

  defp check_reply(state, actor, channel, id) do
    Kitsulan.Messages.History.check(
      Kitsulan.Messages.History.live_floor(state, actor, channel),
      id
    )
  end

  defp payload?(attrs),
    do:
      Map.get(attrs, :attachments, []) != [] or Map.get(attrs, :stickers, []) != [] or
        Map.get(attrs, :forward) != nil
end
