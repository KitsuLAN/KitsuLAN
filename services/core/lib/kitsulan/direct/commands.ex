defmodule Kitsulan.Direct.Commands do
  @moduledoc """
  Команды личного канала — их выполняет его процесс (`Kitsulan.Direct.Server`).
  Хранение — общее с гильдиями (`Kitsulan.Messages.Store`).

  Ролей и @everyone нет. В счётчик входят все непрочитанные сообщения (Р51).
  В парном диалоге блокировка запрещает доставку. В группе переписка
  продолжается, сообщения заблокированных авторов скрывает клиент.

  Реакции и закрепы (Р75) доступны участникам в пределах их истории. Поставить реакцию и
  закрепить — тогда же, когда можно писать; снять свою реакцию и открепить —
  всегда, как править своё после блокировки.
  """

  import Ecto.Query

  alias Kitsulan.{Account, Direct, Error, OfflineAction, Repo}
  alias Kitsulan.Direct.{Participant, State}
  alias Kitsulan.Files.Holds
  alias Kitsulan.Messages.{Attachments, Embeds, ReadStates, Store}
  alias Kitsulan.Settings.NotificationSetting

  @levels [:inherit, :all, :mentions, :none]
  # Настройки гильдии и её каналов, которых у личного канала нет.
  @not_direct [
    :suppress_everyone,
    :suppress_roles,
    :hide_unread_badge,
    :hide_muted_channels,
    :collapsed
  ]

  def send(%State{} = state, actor, attrs) do
    with {:ok, me} <- participant(state, actor),
         {:ok, content} <- Store.check_content(attrs.content, actor, payload?(attrs)),
         :ok <- deliverable(me, "сообщение не доставлено"),
         :ok <- check_recipients(state, me, attrs) do
      # Повтор отправки ловит таблица мутаций (Р89) или Idempotency-Key у HTTP.
      create(state, me, content, attrs)
    end
  end

  # Проверка после права на доставку, до публикации и раскрытия канала.
  # В заметках адресат и автор совпадают. Спойлер не является отметкой 18+.
  def check_media(%{user_id: id, peer_id: id}, _attrs), do: :ok

  def check_media(%{user_id: from, peer_id: to}, attrs) do
    files = Map.get(attrs, :attachments, [])
    embeds = get_in(attrs, [:forward, "embeds"]) || []

    if Enum.any?(files, &(&1["sensitive"] == true)) or
         Enum.any?(Kitsulan.Messages.Embeds.files(embeds), &(&1["sensitive"] == true)) do
      {key, fallback} =
        if Kitsulan.Relationships.Friends.friends?(from, to),
          do: {:friend_dm_filter, :show},
          else: {:non_friend_dm_filter, :block}

      blocked =
        Enum.any?([from, to], fn id ->
          case Kitsulan.Settings.user_settings(id).fields[key] do
            nil -> fallback == :block
            {:default, _} -> fallback == :block
            {level, _} -> level == :block
          end
        end)

      if blocked,
        do:
          {:error,
           Error.new(:permission_denied, "настройки чата запрещают отправку чувствительных медиа",
             reason: :sensitive_media_blocked
           )},
        else: :ok
    else
      :ok
    end
  end

  defp check_recipients(%{group: false}, me, attrs) do
    if payload?(attrs) and Direct.bot_access(me.user_id, me.peer_id) == true,
      do: {:error, Error.invalid("content", "В ЛС ботов доступен только текст")},
      else: check_media(me, attrs)
  end

  defp check_recipients(state, me, attrs) do
    Enum.reduce_while(Map.keys(state.participants), :ok, fn id, _ ->
      case check_media(%{user_id: me.user_id, peer_id: id}, attrs) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp mentions(%{group: false}, _, _, _), do: []

  defp mentions(state, actor, content, attrs) do
    ids = Kitsulan.Messages.Mentions.group(content, state.participants)

    with true <- Map.get(attrs, :mention_reply_author, false),
         id when is_integer(id) and id > 0 <- attrs.reply_to_id,
         target when target != actor and is_map_key(state.participants, target) <-
           Store.reply_author(state.channel_id, id) do
      Enum.uniq([target | ids])
    else
      _ -> ids
    end
  end

  defp create(state, me, content, attrs) do
    channel_id = state.channel_id

    %{message: message, pts: pts, replies: replies, notified: notified} =
      Store.send!(
        %{
          channel_id: channel_id,
          author_id: me.user_id,
          content: content,
          reply_to_id: attrs.reply_to_id,
          mention_user_ids: mentions(state, me.user_id, content, attrs),
          nonce: attrs.nonce,
          attachments: Map.get(attrs, :attachments, []),
          stickers: Map.get(attrs, :stickers, []),
          notification_nsfw: Map.get(attrs, :notification_nsfw, false),
          forward: Map.get(attrs, :forward)
        },
        nil,
        Map.delete(state.participants, me.user_id)
      )

    # Собеседник узнаёт о канале с первым сообщением — до самого сообщения.
    {state, revealed} = if state.group, do: {state, []}, else: reveal_pair(state, me)

    events =
      revealed ++
        [
          {:message_created, message, pts, people([message], replies)},
          {:read_states_changed, channel_id,
           Map.put(notified, me.user_id, ReadStates.read_up_to(message.id))}
        ]

    {:ok, %{message: message, pts: pts, replies: replies}, state, events}
  end

  def edit(%State{} = state, actor, message_id, content, issued_at_ms) do
    with {:ok, me} <- participant(state, actor),
         :ok <- check_bot_edit(me),
         {:ok, message} <- Store.fetch(state.channel_id, message_id),
         :ok <- own(message, actor, "править можно только своё"),
         :ok <- not_call(message, "звонок не правится"),
         :ok <- Store.not_forward(message),
         {:ok, content} <- Store.check_content(content, actor, Store.payload?(message)) do
      issued = OfflineAction.issued_at(issued_at_ms)

      if Kitsulan.Time.after?(message.edit_issued_at, Kitsulan.Time.from_ms(issued)) do
        [message] = Store.with_reactions([message], actor)
        {:ok, %{message: message, pts: 0, applied: false}, state, []}
      else
        changes =
          if state.group,
            do: [mention_user_ids: Kitsulan.Messages.Mentions.group(content, state.participants)],
            else: []

        {updated, pts} = Store.update!(message, content, issued, changes)

        updated = Store.with_reactors(updated)

        {:ok, %{message: updated, pts: pts, applied: true}, state,
         [{:message_updated, updated, pts, people([updated])}]}
      end
    end
  end

  defp check_bot_edit(%{peer_id: peer, user_id: uid}) when peer != uid do
    if Direct.bot_access(uid, peer) == false,
      do: {:error, Error.new(:permission_denied, "ЛС бота недоступны")},
      else: :ok
  end

  defp check_bot_edit(_), do: :ok

  def delete(%State{} = state, actor, message_ids) do
    message_ids = Enum.uniq(message_ids)

    with {:ok, _me} <- participant(state, actor),
         :ok <-
           if(length(message_ids) <= Store.max_delete(),
             do: :ok,
             else:
               {:error, Error.invalid("message_ids", "не больше #{Store.max_delete()} за раз")}
           ) do
      case Store.found(state.channel_id, message_ids) do
        [] ->
          {:ok, 0, state, []}

        found ->
          if Enum.all?(found, &(&1.author_id == actor and &1.kind != :call)) do
            ids = Enum.map(found, & &1.id)

            # Ссылки на вложения и картинки превью снимает та же функция — через очередь (Р205).
            pts = Store.delete!(state.channel_id, ids)

            {:ok, pts, state, [{:messages_deleted, state.channel_id, ids, pts}]}
          else
            {:error,
             Error.new(:permission_denied, "в личном канале удаляют только своё и не звонки")}
          end
      end
    end
  end

  # Из панели администратора инстанса (Р365): участником быть не нужно.
  def admin_delete(%State{} = state, message_id) do
    case Store.found(state.channel_id, [message_id]) do
      [] ->
        {:ok, 0, state, []}

      [message] ->
        pts = Store.delete!(state.channel_id, [message.id])
        {:ok, 1, state, [{:messages_deleted, state.channel_id, [message.id], pts}]}
    end
  end

  # --- Реакции и закрепы (Р75) ---

  def add_reaction(%State{} = state, actor, message_id, emoji) do
    with {:ok, me} <- participant(state, actor),
         :ok <- deliverable(me, "реакция не доставлена"),
         {:ok, change} <- Store.add_reaction(state.channel_id, message_id, actor, emoji),
         do: changed(state, :reaction_updated, change)
  end

  # В личном канале — только свою (Р294).
  def remove_reaction(%State{} = state, actor, message_id, emoji, user_id) do
    with {:ok, _me} <- participant(state, actor),
         :ok <- own_reaction(actor, user_id),
         {:ok, change} <- Store.remove_reaction(state.channel_id, message_id, actor, emoji),
         do: changed(state, :reaction_updated, change)
  end

  @doc "Снять все реакции — в личном канале нельзя никому (Р294)."
  def clear_reactions(%State{} = state, actor) do
    with {:ok, _me} <- participant(state, actor), do: own_reaction(actor, nil)
  end

  defp own_reaction(actor, user_id) when user_id in [0, actor], do: :ok

  defp own_reaction(_actor, _user_id),
    do: {:error, Error.new(:permission_denied, "в личном канале чужие реакции не снимаются")}

  def pin(%State{} = state, actor, message_id) do
    with {:ok, me} <- participant(state, actor),
         :ok <- deliverable(me, "закреп не доставлен"),
         {:ok, change} <- Store.pin(state.channel_id, message_id, actor),
         do: changed(state, :pin_updated, change)
  end

  def unpin(%State{} = state, actor, message_id) do
    with {:ok, _me} <- participant(state, actor),
         {:ok, change} <- Store.unpin(state.channel_id, message_id, actor),
         do: changed(state, :pin_updated, change)
  end

  # --- Превью ссылок (Ш6в) ---

  @doc "Свежие карточки от фоновой задачи (`Kitsulan.Messages.Embeds`)."
  def apply_embeds(%State{} = state, message_id, content, fresh) do
    with {:ok, message} <- Store.fetch(state.channel_id, message_id),
         do: updated(state, Embeds.apply_fresh(message, content, fresh))
  end

  @doc "Убрать или вернуть превью (Р226): модераторов нет — только автору."
  def suppress_embeds(%State{} = state, actor, message_id, suppressed) do
    with {:ok, _me} <- participant(state, actor),
         {:ok, message} <- Store.fetch(state.channel_id, message_id),
         :ok <- own(message, actor, "превью убирает автор") do
      case Embeds.suppress(message, suppressed) do
        :unchanged ->
          [message] = Store.with_reactions([message], actor)
          {:ok, %{message: message, pts: 0}, state, []}

        changed ->
          updated(state, changed)
      end
    end
  end

  @doc "Убрать вложение (Р352): только автору; без вложения сообщение пусто — удаляется целиком."
  def delete_attachment(%State{} = state, actor, message_id, index, blake3) do
    with {:ok, _me} <- participant(state, actor),
         {:ok, message} <- Store.fetch(state.channel_id, message_id),
         :ok <- not_call(message, "звонок не правится"),
         :ok <- own(message, actor, "убрать вложение может только автор") do
      case Attachments.remove(message, index, blake3) do
        {:removed, message, pts} ->
          {:ok, result, state, events} = updated(state, {:changed, message, pts})
          {:ok, Map.put(result, :deleted, false), state, events}

        {:deleted, id, pts} ->
          {:ok, %{message: nil, pts: pts, deleted: true}, state,
           [{:messages_deleted, state.channel_id, [id], pts}]}

        {:error, _error} = error ->
          error
      end
    end
  end

  @doc "Спойлер и описание вложения после отправки (Р290): модераторов нет — только автору."
  def edit_attachment(%State{} = state, actor, message_id, index, blake3, changes) do
    with {:ok, _me} <- participant(state, actor),
         {:ok, message} <- Store.fetch(state.channel_id, message_id),
         :ok <- own(message, actor, "вложение меняет автор") do
      case Attachments.edit(message, index, blake3, changes) do
        :unchanged ->
          [message] = Store.with_reactions([message], actor)
          {:ok, %{message: message, pts: 0}, state, []}

        {:changed, _message, _pts} = changed ->
          updated(state, changed)

        {:error, _error} = error ->
          error
      end
    end
  end

  @doc "Закреп большого вложения на узле (Ш6г, Р229): как в гильдии."
  def pin_attachment(%State{} = state, message_id, hex, pinned, until) do
    with {:ok, message} <- Store.fetch(state.channel_id, message_id) do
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
     [{:message_updated, message, pts, people([message])}]}
  end

  defp deliverable(%{join_id: _}, _text), do: :ok
  defp deliverable(%{user_id: id, peer_id: id}, _text), do: :ok

  defp deliverable(me, text) do
    if Direct.deliverable?(me.user_id, me.peer_id),
      do: :ok,
      else: {:error, Direct.refusal(me.user_id, me.peer_id, text)}
  end

  defp changed(state, _kind, :unchanged), do: {:ok, 0, state, []}
  defp changed(state, kind, {:changed, change}), do: {:ok, change.pts, state, [{kind, change}]}

  @doc "Чтение — только участнику; в ответ — его строка участника."
  def access(%State{} = state, viewer) do
    with {:ok, me} <- participant(state, viewer), do: {:ok, me, state, []}
  end

  def close(%State{} = state, user_id) do
    with {:ok, me} <- participant(state, user_id) do
      cond do
        me.peer_id == user_id -> {:error, Error.new(:not_found, "канал не найден")}
        not me.visible -> {:ok, :ok, state, []}
        true -> hide(state, me)
      end
    end
  end

  defp hide(state, me) do
    # Тот же замок аккаунта, что у set_pin. Закрытый канал не может остаться закреплённым.
    {:ok, {hidden, rows}, version} =
      Account.change(me.user_id, fn version ->
        hidden = save!(me, visible: false, version: version)

        %{rows: rows} =
          Repo.query!(
            """
            UPDATE account_states SET pinned_direct_ids = array_remove(pinned_direct_ids, $2)
            WHERE user_id = $1 AND $2 = ANY(pinned_direct_ids)
            RETURNING pinned_direct_ids
            """,
            [me.user_id, state.channel_id]
          )

        {:ok, {hidden, rows}}
      end)

    pins = for [ids] <- rows, do: {:direct_pins_updated, me.user_id, version, ids}

    events =
      pins ++
        [
          {:direct_channel_closed, me.user_id, state.channel_id},
          {:account_version, me.user_id, version}
        ]

    {:ok, :ok, put_in(state.participants[me.user_id], hidden), events}
  end

  @doc "Открыть уже существующий канал: открывшему он становится виден."
  def reveal(%State{} = state, user_id) do
    with {:ok, me} <- participant(state, user_id) do
      if me.visible do
        {:ok, Direct.view(me), state, []}
      else
        {me, version} = show!(me)
        view = Direct.view(me)

        {:ok, view, put_in(state.participants[user_id], me),
         [{:direct_channel_created, user_id, view}, {:account_version, user_id, version}]}
      end
    end
  end

  @doc """
  Уведомления личного канала (Р52) — по времени действия, как у гильдии.
  Строка — в общей таблице настроек с `guild_id` nil; писатель строк канала
  один — его процесс, поэтому без upsert.
  """
  def set_notifications(%State{} = state, user_id, attrs) do
    with {:ok, _me} <- participant(state, user_id),
         :ok <- check_values(attrs) do
      issued = Kitsulan.Time.from_ms(OfflineAction.issued_at(attrs.issued_at_ms))
      target = setting_query(user_id, state.channel_id)
      current = Repo.one(target)

      if current && Kitsulan.Time.after?(current.updated_at, issued) do
        {:ok, %{setting: current, applied: false}, state, []}
      else
        # Строка потока аккаунта (Р87): версия — в той же транзакции.
        {:ok, setting, version} =
          Account.change(user_id, fn version ->
            values = %{
              unread_badges: Kitsulan.Settings.badge_level(attrs, current),
              level: attrs.level,
              muted: attrs.muted,
              muted_until: Kitsulan.Time.from_ms(attrs.muted_until_ms),
              updated_at: issued,
              version: version
            }

            if current do
              Repo.update_all(target, set: Map.to_list(values))
              {:ok, struct(current, values)}
            else
              row = Map.merge(values, %{user_id: user_id, channel_id: state.channel_id})
              {:ok, Repo.insert!(struct(NotificationSetting, row))}
            end
          end)

        {:ok, %{setting: setting, applied: true}, state,
         [
           {:notification_settings_updated, user_id, setting},
           {:account_version, user_id, version}
         ]}
      end
    end
  end

  defp setting_query(user_id, channel_id) do
    from s in NotificationSetting,
      where: s.user_id == ^user_id and s.channel_id == ^channel_id and is_nil(s.guild_id)
  end

  # Со вложениями (Ш6а) или стикерами (Р292) текст не обязателен.
  defp payload?(attrs),
    do:
      Map.get(attrs, :attachments, []) != [] or Map.get(attrs, :stickers, []) != [] or
        Map.get(attrs, :forward) != nil

  # --- Внутреннее ---

  defp participant(state, user_id) do
    case state.participants[user_id] do
      nil -> {:error, Error.new(:not_found, "канал не найден")}
      me -> {:ok, me}
    end
  end

  defp own(message, actor, text),
    do:
      if(message.author_id == actor, do: :ok, else: {:error, Error.new(:permission_denied, text)})

  # Сообщение-звонок (Р284) ведёт ядро: ни правки, ни удаления.
  defp not_call(%{kind: :call}, text), do: {:error, Error.new(:permission_denied, text)}
  defp not_call(_message, _text), do: :ok

  @doc "Вернуть диалог до доставки сообщения или звонка, включая отправку с другого устройства."
  def reveal_pair(state, me) do
    {state, peer_events} = reveal_peer(state, state.participants[me.peer_id])
    {state, own_events} = reveal_peer(state, state.participants[me.user_id])
    {state, peer_events ++ own_events}
  end

  defp reveal_peer(state, %Participant{visible: true}), do: {state, []}

  defp reveal_peer(state, peer) do
    {peer, version} = show!(peer)

    {put_in(state.participants[peer.user_id], peer),
     [
       {:direct_channel_created, peer.user_id, Direct.view(peer)},
       {:account_version, peer.user_id, version}
     ]}
  end

  # Канал стал виден участнику — строка потока его аккаунта (Р87).
  defp show!(participant) do
    {:ok, shown, version} =
      Account.change(participant.user_id, fn version ->
        {:ok, save!(participant, visible: true, version: version)}
      end)

    {shown, version}
  end

  defp save!(participant, changes),
    do: participant |> Ecto.Changeset.change(changes) |> Repo.update!()

  defp check_values(attrs) do
    cond do
      attrs.level not in @levels ->
        {:error, Error.invalid("level", "неизвестный уровень уведомлений")}

      Map.get(attrs, :unread_badges, :legacy) not in [:legacy | @levels] ->
        {:error, Error.invalid("unread_badges", "неизвестный уровень индикатора")}

      Map.get(attrs, :hide_new_posts) == true ->
        {:error, Error.invalid("hide_new_posts", "только для форума или медиаканала")}

      attrs.muted_until_ms < 0 ->
        {:error, Error.invalid("muted_until_ms", "время не может быть отрицательным")}

      Enum.any?(@not_direct, &Map.fetch!(attrs, &1)) ->
        field = Enum.find(@not_direct, &Map.fetch!(attrs, &1))
        {:error, Error.invalid(to_string(field), "у личного канала этой настройки нет")}

      true ->
        :ok
    end
  end

  # Люди пачки (Р20): участие в гильдии у личного канала нет.
  defp people(messages, replies \\ nil) do
    replies = replies || Store.replies(messages)
    %{users: Store.users(Store.user_ids(messages, replies)), members: [], replies: replies}
  end

  @doc "Люди пачки для чтения истории — как при рассылке."
  def batch_people(messages), do: people(messages)
end
