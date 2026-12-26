defmodule KitsulanWeb.Gateway.Session do
  @moduledoc """
  Сессия шлюза (docs/contracts/transport.md § 2). Живёт отдельно от
  соединения WebSocket: соединение рвётся — сессия ещё `resume_window_ms`
  держит буфер долговечных событий, и `Resume` с нового соединения
  продолжает её без потерь.

  * Долговечные события получают `seq` 1, 2, 3, …, лежат в буфере, пока
    клиент не подтвердит их пульсом. Переполнение буфера (медленный клиент) —
    сессия закрывается, а не теряет события молча.
  * На гильдии сессия подписана в процессах гильдий (`Guilds.Server.subscribe/3`)
    и следит за ними: процесс гильдии упал — переподписка и свежий снимок.
  * PubSub `user:<id>` — вступление в гильдию, прочитанное с других
    устройств; `device:<id>` — отзыв устройства (закрытие с кодом 4009).
  * Мимолётное (присутствие, «печатает…», счётчики, `MembersChunk`) идёт с
    `seq` 0 мимо буфера. Присутствие сессия сверяет с тем, что клиенту уже
    сказано (`presence_sent`): от двух общих гильдий статус приходит один
    раз. Без соединения «печатает…» пропадает, а изменившиеся статусы и
    счётчики копятся и уходят после `Resumed` — уже текущими.
  * Пассивный режим (Р367, `Sync.passive` и `Focus`; решения — `Gateway.Passive`):
    события о сообщениях каналов вне фокуса не идут и не лежат в буфере — канал
    попадает в `ChannelHeads` (не чаще раза в `heads_interval_ms`); присутствие,
    счётчики и голос, которые клиенту сейчас не нужны, копятся, как без
    соединения, и уходят, когда станут нужны: смена фокуса или режима, слежка,
    `Resumed`.
  """

  use GenServer, restart: :temporary

  require Logger

  alias Kitsulan.{Account, Guilds, Presence, Relationships, Settings}
  alias Kitsulan.Guilds.Visit
  alias Kitsulan.Guilds.Members
  alias Kitsulan.Guilds.Server, as: GuildServer
  alias Kitsulan.Messages
  alias Kitsulan.Messages.ReadStates
  alias KitsulanWeb.Gateway.{Passive, Wire}

  @registry KitsulanWeb.Gateway.Registry
  @supervisor KitsulanWeb.Gateway.Supervisor

  defstruct [
    :id,
    :user,
    :device_id,
    :connection,
    :connection_ref,
    :detach_timer,
    :presence_ref,
    :visit,
    :visit_timer,
    status: :online,
    # Клиент сессии — на телефоне (`Sync.client`): присутствие «с телефона» (29.11).
    mobile: false,
    # Статус-текст из настроек и их версия (Р293) — для `Presence`.
    custom_status: {nil, 0},
    seq: 0,
    buffer: :queue.new(),
    buffer_count: 0,
    buffer_bytes: 0,
    # guild_id => ref наблюдения за процессом гильдии
    guilds: %{},
    # Что клиент знает о присутствии: user_id => `t:Kitsulan.Presence.t/0`; нет ключа — не в сети.
    presence_sent: %{},
    # Без соединения: чьи статусы могли измениться и последние счётчики гильдий.
    presence_stale: MapSet.new(),
    counts_stale: %{},
    # Видимые личные каналы: channel_id => %{peer_id, can_send} — для
    # DirectChannelUpdated, когда меняются общие гильдии или блокировки.
    group_joins: %{},
    direct: %{},
    direct_pins_version: 0,
    friendships: %{},
    # Чей профиль клиенту уже сказан: user_id => updated_at. Одно изменение
    # приходит от каждой общей гильдии, клиенту — одно, и не старее сказанного.
    users_sent: %{},
    # Последняя подписка на список участников: guild_id => {channel_id, ranges} —
    # повторить, если процесс гильдии перезапустился (Р76).
    member_lists: %{},
    # Гильдии, чьи обновления списка ушли в никуда без соединения: следующая
    # подписка клиента получит все диапазоны заново.
    member_lists_missed: MapSet.new(),
    # Подписка на ветки сообществ (Р360): guild_id => {active, member_list_thread_ids} — повторить, если
    # процесс гильдии перезапустился.
    thread_subs: %{},
    # Голос (Ш7): кого клиенту сказано в голосе — connection_id => {guild_id, user_id};
    # гильдии, чьи голосовые события ушли в никуда без соединения или в пассивном режиме, —
    # guild_id => был ли среди них свой голос; клиент получит их голос заново, с уходами.
    voice_sent: %{},
    voice_stale: %{},
    # Звонки в личных каналах (Р283), чьи события ушли в никуда без соединения: после
    # `Resumed` — звонок заново или его конец.
    calls_stale: MapSet.new(),
    # Пассивный режим (Р367): режим, фокус и что нужно для решений.
    passive: %Passive{},
    # Каналы вне фокуса, где что-то изменилось: channel_id => guild_id; таймер кадра и когда ушёл
    # прошлый (монотонные мс).
    heads: %{},
    heads_timer: nil,
    heads_at: nil,
    # Слежка за присутствием (`WatchPresence`): guild_id => user_id — в пассивном режиме присутствие
    # только их и собеседников личных каналов.
    watching: %{}
  ]

  # --- Входы для соединения ---

  @doc """
  Новая сессия для `Sync`: статус, подписки и кадр `Synced` — разница по
  потокам от версий, которые клиент прислал (`known`).
  """
  @spec start(
          Kitsulan.Identity.User.t(),
          Kitsulan.Identity.Device.t(),
          pid(),
          Presence.status(),
          %{
            account_version: non_neg_integer(),
            guilds: %{non_neg_integer() => non_neg_integer()},
            instance_version: non_neg_integer()
          },
          %{optional(:mobile) => boolean(), optional(:passive) => boolean()}
        ) :: {:ok, pid(), binary()} | {:error, term()}
  def start(user, device, connection, status, known, opts \\ %{}) do
    id = :crypto.strong_rand_bytes(16)

    args = %{
      id: id,
      user: user,
      device_id: device.id,
      connection: connection,
      status: status,
      mobile: Map.get(opts, :mobile, false),
      passive: Map.get(opts, :passive, false)
    }

    with {:ok, pid} <- DynamicSupervisor.start_child(@supervisor, {__MODULE__, args}) do
      {:ok, pid, GenServer.call(pid, {:sync, known}, 30_000)}
    end
  end

  @doc """
  Сессия по id — здесь или на другом узле кластера ядра (Р342, группа `:pg`): `Resume` мог прийти на
  любой узел, соединение тогда работает с сессией там.
  """
  @spec lookup(binary()) :: {:ok, pid()} | :error
  def lookup(id) do
    case Registry.lookup(@registry, id) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        case :pg.get_members(KitsulanWeb.Gateway.groups(), {:session, id}) do
          [pid | _] -> {:ok, pid}
          [] -> :error
        end
    end
  end

  @doc "`Resume`: кадры после `last_seq` — или почему продолжить нельзя."
  @spec attach(pid(), pid(), non_neg_integer(), non_neg_integer()) ::
          {:ok, [binary()]} | {:error, :invalid_seq | :expired | :foreign}
  def attach(session, connection, last_seq, device_id) do
    GenServer.call(session, {:attach, connection, last_seq, device_id})
  catch
    :exit, _ -> {:error, :expired}
  end

  @doc "Пульс: события до `seq` клиент получил — буфер их забывает."
  def ack(session, seq), do: GenServer.cast(session, {:ack, seq})

  @doc "`UpdatePresence`."
  def update_presence(session, status), do: GenServer.cast(session, {:update_presence, status})

  @doc "`StartTyping`."
  def typing(session, guild_id, channel_id),
    do: GenServer.cast(session, {:typing, guild_id, channel_id})

  @doc "`WatchPresence`."
  def watch(session, guild_id, user_ids),
    do: GenServer.cast(session, {:watch, guild_id, user_ids})

  @doc "`SubscribeMemberList`: ответы — `MemberListUpdate`; `row_ops` — построчно (Р372)."
  def subscribe_member_list(session, guild_id, channel_id, ranges, row_ops \\ false),
    do: GenServer.cast(session, {:member_list, guild_id, channel_id, ranges, row_ops})

  @doc "`SubscribeThreads` (Р360): ответы — `ThreadListSync` и `ThreadMemberList`."
  def subscribe_threads(session, guild_id, active, thread_ids),
    do: GenServer.cast(session, {:threads, guild_id, active, thread_ids})

  @doc """
  `UpdateVoiceState` (Ш7): вход, флаги, выход. Ответ — этому соединению: `VoiceServerUpdated`
  или `VoiceRejected`.
  """
  def voice(session, %{} = frame), do: GenServer.cast(session, {:voice, frame})

  @doc "`Focus` (Р367): режим и фокус заменяют прежние."
  def focus(session, passive, guild_id, channel_ids),
    do: GenServer.cast(session, {:focus, passive, guild_id, channel_ids})

  @doc "`RequestMembers`: ответ — `MembersChunk` текущему соединению."
  def request_members(session, %{} = request),
    do: GenServer.cast(session, {:request_members, request})

  def start_link(args),
    do: GenServer.start_link(__MODULE__, args, name: {:via, Registry, {@registry, args.id}})

  # --- GenServer ---

  @impl true
  def init(args) do
    # Видна всему кластеру ядра (Р342): `Resume` на другом узле найдёт её.
    :ok = :pg.join(KitsulanWeb.Gateway.groups(), {:session, args.id}, self())
    Phoenix.PubSub.subscribe(Kitsulan.PubSub, "user:#{args.user.id}")
    Phoenix.PubSub.subscribe(Kitsulan.PubSub, "device:#{args.device_id}")

    # Поток инстанса — главная (Ш5.4а, Р112): подписка до чтения в `Sync`,
    # правка между ними придёт событием и не потеряется.
    Phoenix.PubSub.subscribe(Kitsulan.PubSub, Kitsulan.Home.topic())
    Phoenix.PubSub.subscribe(Kitsulan.PubSub, Kitsulan.InstanceBadges.topic())

    # Беда на сервере (Р298) — администраторам: подписка до `Sync`, как у главной.
    if Kitsulan.Identity.admin?(args.user),
      do: Phoenix.PubSub.subscribe(Kitsulan.PubSub, Kitsulan.Health.problems_topic())

    {:ok,
     %__MODULE__{
       id: args.id,
       user: args.user,
       device_id: args.device_id,
       connection: args.connection,
       connection_ref: Process.monitor(args.connection),
       presence_ref: Process.monitor(Presence),
       status: args.status,
       mobile: args.mobile,
       passive: %Passive{on: args.passive}
     }}
  end

  @impl true
  def handle_call({:sync, known}, _from, state) do
    user_id = state.user.id

    # Статус — до подписок: запущенные гильдии разошлют его, а запускаемые
    # подписками прочтут уже из Presence. Статус-текст — из настроек: правка
    # после чтения придёт событием (подписка на `user:` — в `init`).
    state = %{state | custom_status: Settings.custom_status(Settings.user_settings(user_id))}
    :ok = Presence.set(user_id, self(), state.status, state.mobile, state.custom_status)

    # Версия аккаунта — до чтения его строк: изменение между ними придёт
    # строкой новее версии и повторится, а не потеряется.
    {account_version, pinned_direct_ids} = Account.head(user_id)

    # Уровни уведомлений — и для `Synced`, и для пассивного режима (Р373).
    notifications = Settings.notification_settings(user_id)
    state = %{state | passive: Passive.new(state.passive.on, notifications)}

    {snapshots, state} =
      Enum.flat_map_reduce(Guilds.member_guild_ids(user_id), state, fn guild_id, state ->
        case subscribe(state, guild_id) do
          {:ok, snapshot, state} -> {[snapshot], state}
          {:error, state} -> {[], state}
        end
      end)

    direct = Kitsulan.Direct.list(user_id)

    account =
      user_id
      |> personal(known.account_version, direct, notifications)
      |> Map.put(:version, account_version)
      |> Map.put(:pinned_direct_ids, pinned_direct_ids)
      |> Map.put(:direct_groups, Kitsulan.Direct.Groups.list(user_id))

    guilds = Enum.map(snapshots, &{&1, structure_stale?(&1, known), lobby_stale?(&1, known)})

    # Головы и прочитанное всех видимых каналов и активных веток, где человек участник (Р360), —
    # пачкой (Р106).
    channels =
      for(
        snapshot <- snapshots,
        {id, forum} <-
          for(
            c <- snapshot.channels,
            Kitsulan.Guilds.Channel.messages?(c.kind) or not is_nil(c.forum),
            do: {c.id, not is_nil(c.forum)}
          ) ++
            for(view <- snapshot.threads, do: {view.thread.id, false}),
        do: %{
          channel_id: id,
          forum: forum,
          guild_id: snapshot.guild.id,
          default_last_read: ReadStates.default_last_read(snapshot.self_member)
        }
      ) ++
        for view <- direct do
          %{
            channel_id: view.participant.channel_id,
            guild_id: 0,
            default_last_read: ReadStates.default_last_read(view.participant)
          }
        end

    groups =
      for g <- account.direct_groups,
          do: %{
            guild_id: 0,
            channel_id: g.channel_id,
            default_last_read: max(0, g.history_floor - 1)
          }

    channels = channels ++ groups
    {views, heads} = ReadStates.views(user_id, channels)

    heads =
      Enum.reduce(account.direct_groups, heads, fn g, acc ->
        case acc[g.channel_id] do
          %{last_message_id: last} = head when last < g.history_floor ->
            Map.put(acc, g.channel_id, %{head | last_message_id: 0})

          _ ->
            acc
        end
      end)

    ids = Enum.map(channels, &{&1.guild_id, &1.channel_id})

    # Главная — только если у клиента другая версия.
    {home_version, page} = Kitsulan.Home.current()

    # Сборка веб-клиента на сервере (Р279) — всегда: другая у клиента — пора перезагрузиться.
    home = %{
      version: home_version,
      page: if(home_version != known.instance_version, do: page),
      client_build: Kitsulan.ClientBuild.expected(),
      # Билет на аватары и баннеры (Р22) — до первой отрисовки людей у клиента.
      profile_images:
        case Kitsulan.Files.ticket(user_id, Kitsulan.Files.profile_namespace()) do
          {:ok, ticket} -> KitsulanWeb.Rpc.Proto.profile_images_ticket(ticket)
          {:error, _} -> nil
        end,
      # Идущие звонки в личных каналах (Р283).
      direct_calls:
        Kitsulan.Direct.calls(Enum.map(direct, & &1.participant.channel_id)) ++
          Enum.flat_map(account.direct_groups, fn group ->
            case Kitsulan.Direct.Server.call_view(group.channel_id) do
              nil -> []
              view -> [group_view(view, group)]
            end
          end),
      # Беда на сервере (Р298) — только администратору; дальше — событием.
      instance_health: if(Kitsulan.Identity.admin?(state.user), do: Kitsulan.Health.problems())
    }

    # До READY интерфейс проверит, доступен ли сохранённый канал.
    state = refresh_visit(state, :sync)
    account = Map.put(account, :visit, state.visit)
    frame = Wire.synced(state.id, state.user, account, guilds, ids, heads, views, home)

    direct =
      Map.new(direct, fn view ->
        {view.participant.channel_id,
         %{peer_id: view.participant.peer_id, can_send: view.can_send}}
      end)

    friendships = Map.new(account.friendships, &{&1.user_id, &1})
    for {id, entry} <- friendships, do: watch_friend(id, state.friendships[id], entry)

    {:reply, Wire.encode(frame),
     %{
       state
       | group_joins: Map.new(account.direct_groups, &{&1.channel_id, &1.join_id}),
         direct: direct,
         direct_pins_version: account_version,
         friendships: friendships
     }}
  end

  def handle_call({:attach, _connection, _last_seq, device_id}, _from, %{device_id: own} = state)
      when device_id != own,
      do: {:reply, {:error, :foreign}, state}

  def handle_call({:attach, _connection, last_seq, _device_id}, _from, %{seq: seq} = state)
      when last_seq > seq,
      do: {:reply, {:error, :invalid_seq}, state}

  def handle_call({:attach, connection, last_seq, _device_id}, _from, state) do
    if last_seq + 1 < oldest_buffered(state) or
         state.group_joins != Kitsulan.Direct.GroupChat.joins(state.user.id) do
      {:reply, {:error, :expired}, state}
    else
      if state.connection_ref, do: Process.demonitor(state.connection_ref, [:flush])
      if state.detach_timer, do: Process.cancel_timer(state.detach_timer)

      send(self(), :visit_resume)
      frames = for {seq, frame} <- :queue.to_list(state.buffer), seq > last_seq, do: frame
      :ok = Presence.set(state.user.id, self(), state.status, state.mobile, state.custom_status)
      {ephemeral, state} = flush_stale(state)
      {heads, state} = heads_frames(state)

      {:reply, {:ok, frames ++ ephemeral ++ heads},
       %{
         state
         | connection: connection,
           connection_ref: Process.monitor(connection),
           detach_timer: nil
       }}
    end
  end

  @impl true
  def handle_cast({:ack, seq}, state), do: {:noreply, trim(state, seq)}

  def handle_cast({:update_presence, status}, %{status: status} = state), do: {:noreply, state}

  def handle_cast({:update_presence, status}, state) do
    :ok = Presence.set(state.user.id, self(), status, state.mobile, state.custom_status)
    {:noreply, %{state | status: status}}
  end

  def handle_cast({:typing, 0, channel_id}, state) do
    if Map.has_key?(state.direct, channel_id),
      do: Kitsulan.Direct.Server.typing(channel_id, state.user.id)

    {:noreply, state}
  end

  def handle_cast({:typing, guild_id, channel_id}, state) do
    if Map.has_key?(state.guilds, guild_id),
      do: GuildServer.typing(guild_id, state.user.id, channel_id)

    {:noreply, state}
  end

  def handle_cast({:watch, guild_id, user_ids}, state) do
    if Map.has_key?(state.guilds, guild_id) do
      GuildServer.watch(guild_id, self(), user_ids)

      watching =
        if user_ids == [],
          do: Map.delete(state.watching, guild_id),
          else: Map.put(state.watching, guild_id, MapSet.new(user_ids))

      # В пассивном режиме статусы новых в слежке могли копиться (Р367).
      {:noreply, push_stale(%{state | watching: watching})}
    else
      {:noreply, state}
    end
  end

  # Режим и фокус (Р367): накопленное, что теперь нужно, и головы — сразу.
  def handle_cast({:focus, on, guild_id, channel_ids}, state) do
    state = %{state | passive: Passive.focus(state.passive, on, guild_id, channel_ids)}
    state = push_stale(state)
    {heads, state} = if state.connection, do: heads_frames(state), else: {[], state}
    push(state, heads)
    {:noreply, state}
  end

  def handle_cast({:member_list, guild_id, channel_id, ranges, row_ops}, state) do
    if Map.has_key?(state.guilds, guild_id) do
      reset? = MapSet.member?(state.member_lists_missed, guild_id)
      GuildServer.subscribe_member_list(guild_id, self(), channel_id, ranges, reset?, row_ops)

      member_lists =
        if ranges == [],
          do: Map.delete(state.member_lists, guild_id),
          else: Map.put(state.member_lists, guild_id, {channel_id, ranges, row_ops})

      {:noreply,
       %{
         state
         | member_lists: member_lists,
           member_lists_missed: MapSet.delete(state.member_lists_missed, guild_id)
       }}
    else
      {:noreply, state}
    end
  end

  def handle_cast({:threads, guild_id, active, thread_ids}, state) do
    if Map.has_key?(state.guilds, guild_id) do
      GuildServer.subscribe_threads(guild_id, self(), active, thread_ids)

      thread_subs =
        if active or thread_ids != [],
          do: Map.put(state.thread_subs, guild_id, {active, thread_ids}),
          else: Map.delete(state.thread_subs, guild_id)

      {:noreply, %{state | thread_subs: thread_subs}}
    else
      {:noreply, state}
    end
  end

  def handle_cast({:voice, frame}, state) do
    reply =
      cond do
        # Выход из звонка в личном канале (Р283): клиент канала не называет — он там, где
        # подключение (Р369: номер подключения; 0 — подключения этой сессии во всех звонках).
        frame.guild_id == 0 and frame.channel_id == 0 ->
          calls =
            for {{:direct, channel_id}, connection_id} <- Kitsulan.Voice.claims(state.user.id),
                frame.connection_id in [0, connection_id],
                uniq: true,
                do: channel_id

          Enum.each(calls, &Kitsulan.Direct.Server.voice_update(&1, self(), state.user.id, frame))
          {:ok, :updated}

        # Звонок в личном канале (Р283): пускать ли — решает процесс канала.
        frame.guild_id == 0 ->
          Kitsulan.Direct.Server.voice_update(frame.channel_id, self(), state.user.id, frame)

        Map.has_key?(state.guilds, frame.guild_id) ->
          GuildServer.voice_update(frame.guild_id, self(), state.user.id, frame)

        true ->
          {:error, :permission_denied}
      end

    case reply do
      {:ok, {:server, info}} ->
        ephemeral(state, Wire.voice_server_updated(info))

      {:ok, {:reserved, info}} ->
        ephemeral(state, Wire.voice_connection_reserved(info))

      {:ok, :updated} ->
        :ok

      {:error, reason} ->
        ephemeral(state, Wire.voice_rejected(frame.guild_id, frame.channel_id, reason))
    end

    {:noreply, state}
  end

  def handle_cast({:request_members, request}, state) do
    # Не участник — пустой ответ: клиент ждёт кусок со своим nonce.
    rows =
      case members_for(request, state.user.id) do
        {:ok, rows} -> rows
        {:error, _} -> []
      end

    sent =
      Enum.reduce(rows, state.presence_sent, fn row, sent ->
        remember(sent, row.user.id, row.presence)
      end)

    ephemeral(state, Wire.members_chunk(request.guild_id, rows, request.nonce))
    {:noreply, %{state | presence_sent: sent}}
  end

  # Конкретные люди — по id, иначе поиск по началу имени.
  defp members_for(%{user_ids: [_ | _] = user_ids} = request, requester),
    do: Members.by_ids(request.guild_id, requester, user_ids)

  defp members_for(request, requester),
    do: Members.search(request.guild_id, requester, request.query, request.limit)

  @impl true
  def handle_info(:visit_resume, state), do: {:noreply, refresh_visit(state, :resume)}
  def handle_info(:visit_changed, state), do: {:noreply, refresh_visit(state, :changed)}

  def handle_info({:visit_message, id, kind, channel, message}, state) do
    if state.connection && state.visit && state.visit.guild.id == id do
      if event = Kitsulan.Messages.visit_event(id, state.user.id, channel, kind, message) do
        ephemeral(state, Wire.visit_event(Wire.guild_event(event, id, state.user.id)))
      end
    end

    {:noreply, state}
  end

  def handle_info({:guild_event, guild_id, {:guild_deleted, _} = event}, state) do
    state = forget_guild(state, guild_id)
    emit(state, Wire.guild_event(event, guild_id, state.user.id))
  end

  def handle_info({:guild_event, guild_id, event}, state) do
    state = %{state | passive: Passive.learn(state.passive, guild_id, event)}

    case Passive.classify(state.passive, guild_id, event, state.user.id) do
      {:head, channel_id} -> {:noreply, add_head(state, guild_id, channel_id)}
      :full -> guild_event(state, guild_id, event)
    end
  end

  # Ответы подписки на ветки (Р360) — мимолётные: после Resume клиент подписывается заново.
  def handle_info({:thread_ephemeral, _guild_id, _event}, %{connection: nil} = state),
    do: {:noreply, state}

  def handle_info({:thread_ephemeral, guild_id, event}, state) do
    ephemeral(state, Wire.guild_event(event, guild_id, state.user.id))
    {:noreply, state}
  end

  def handle_info({:guild_snapshot, guild_id, snapshot}, state) do
    state = voice_known(state, guild_id, snapshot.voice_states)
    state = %{state | passive: Passive.snapshot(state.passive, snapshot)}
    emit(state, Wire.guild_created(Wire.guild_snapshot(snapshot)))
  end

  def handle_info({:guild_removed, guild_id}, state) do
    {state, updates} = state |> forget_guild(guild_id) |> refresh_direct(:all)
    emit_all(state, [Wire.guild_gone(guild_id, false) | updates])
  end

  def handle_info({:joined_guild, guild_id}, state) do
    state = if state.visit && state.visit.guild.id == guild_id, do: drop_visit(state), else: state

    if Map.has_key?(state.guilds, guild_id) do
      {:noreply, state}
    else
      case subscribe(state, guild_id) do
        {:ok, snapshot, state} ->
          {state, updates} = refresh_direct(state, :all)
          settings = Settings.user_settings(state.user.id)

          updates =
            if Map.has_key?(settings.fields, :restricted_guilds) or
                 Map.has_key?(settings.fields, :bot_restricted_guilds),
               do: [Wire.user_settings_updated(settings) | updates],
               else: updates

          emit_all(state, [Wire.guild_created(Wire.guild_snapshot(snapshot)) | updates])

        {:error, state} ->
          {:noreply, state}
      end
    end
  end

  # Готовое прочитанное (Р311 шаг 4): отметка и упоминания — из записи; непрочитанное, если его не
  # прислали, — одним запросом. `nil` — перечитать целиком.
  def handle_info({:read_state_changed, guild_id, channel_id, nil}, state) do
    case Messages.read_state(guild_id, state.user.id, channel_id) do
      {:ok, view} -> emit(state, Wire.read_state_updated(view))
      {:error, _} -> {:noreply, state}
    end
  end

  def handle_info({:read_state_changed, guild_id, channel_id, mark}, state) do
    unread =
      mark.unread ||
        Messages.ReadStates.unread_count(state.user.id, channel_id, mark.last_read)

    emit(
      state,
      Wire.read_state_updated(%{
        guild_id: guild_id,
        channel_id: channel_id,
        last_read_message_id: mark.last_read,
        unread_count: unread,
        mention_count: mark.mention_count
      })
    )
  end

  def handle_info(:connections_changed, state) do
    uid = state.user.id

    connections =
      Kitsulan.Identity.Connections.list(uid, uid)
      |> Enum.map(&struct!(Kitsulan.Identity.V1.ProfileConnection, &1))

    emit(
      state,
      {:connections_changed, %Kitsulan.Gateway.V1.ConnectionsChanged{connections: connections}}
    )
  end

  def handle_info(:saved_media_changed, state) do
    emit(state, {:saved_media_changed, %Kitsulan.Gateway.V1.SavedMediaChanged{}})
  end

  def handle_info(:entrance_sounds_changed, state) do
    emit(state, {:entrance_sounds_changed, %Kitsulan.Gateway.V1.EntranceSoundsChanged{}})
  end

  def handle_info({:entrance_sound, data}, state) do
    ticket = Kitsulan.Voice.EntranceSounds.ticket(state.user.id, data.sound_id)

    ephemeral(
      state,
      {:entrance_sound_play,
       struct!(Kitsulan.Gateway.V1.EntranceSoundPlay, Map.put(data, :ticket, ticket))}
    )

    {:noreply, state}
  end

  def handle_info({:profile_invalidated, id}, state) do
    emit(state, {:profile_invalidated, %Kitsulan.Gateway.V1.ProfileInvalidated{user_id: id}})
  end

  def handle_info(:instance_badges_changed, state) do
    emit(state, {:instance_badges_changed, %Kitsulan.Gateway.V1.InstanceBadgesChanged{}})
  end

  def handle_info({:user_note_updated, target_id}, state) do
    # При конкурирующих записях уведомления могут прийти в обратном порядке.
    note = Kitsulan.Identity.UserNotes.get(state.user.id, target_id)
    emit(state, Wire.user_note_updated(target_id, note))
  end

  def handle_info({:inbox_changed, bookmarks, dismissed}, state) do
    emit(state, Wire.inbox_changed(bookmarks, dismissed))
  end

  def handle_info({:notification_settings_updated, setting}, state) do
    state = %{state | passive: Passive.setting(state.passive, setting)}
    emit(state, Wire.notification_settings_updated(setting))
  end

  # Блокировка с этого или другого устройства — только тому, кто блокирует.
  # Профиль изменился (Kitsulan.Profiles) — от процессов гильдий и PubSub `user:<id>`.
  def handle_info({:user_updated, user}, state) do
    sent = Map.get(state.users_sent, user.id)

    if sent != nil and DateTime.compare(user.updated_at, sent) != :gt do
      {:noreply, state}
    else
      state = %{state | users_sent: Map.put(state.users_sent, user.id, user.updated_at)}
      own? = user.id == state.user.id
      state = if own?, do: %{state | user: user}, else: state
      emit(state, Wire.user_updated(user, own?))
    end
  end

  def handle_info({:friend_presence, id}, state) do
    if match?(%{state: :friend}, state.friendships[id]),
      do: handle_info({:presence, id, nil}, state),
      else: {:noreply, state}
  end

  def handle_info({:friend_changed, peer}, state) do
    current = Relationships.Friends.get(state.user.id, peer)

    if state.friendships[peer] == current do
      {:noreply, state}
    else
      watch_friend(peer, state.friendships[peer], current)

      entries =
        if current,
          do: Map.put(state.friendships, peer, current),
          else: Map.delete(state.friendships, peer)

      {state, updates} = refresh_direct(%{state | friendships: entries}, [peer])
      emit_all(state, [Wire.friendship_updated(peer, current) | updates])
    end
  end

  def handle_info({:block_changed, block}, state) do
    if block.blocked, do: watch_friend(block.blocked_id, state.friendships[block.blocked_id], nil)

    state =
      if block.blocked,
        do: %{state | friendships: Map.delete(state.friendships, block.blocked_id)},
        else: state

    {state, updates} = refresh_direct(state, [block.blocked_id])
    emit_all(state, [Wire.block_updated(block) | updates])
  end

  # --- Личные каналы (Ш4б) — от процессов каналов через PubSub `user:<id>` ---

  def handle_info({:direct_group_changed, id}, state) do
    group = List.first(Kitsulan.Direct.Groups.list(state.user.id, id))

    previous = state.group_joins[id]

    # При смене участия старый буфер нельзя воспроизводить даже после повторного входа.
    state =
      if previous != (group && group.join_id) do
        joins =
          if group,
            do: Map.put(state.group_joins, id, group.join_id),
            else: Map.delete(state.group_joins, id)

        %{state | group_joins: joins, buffer: :queue.new(), buffer_bytes: 0, buffer_count: 0}
      else
        state
      end

    # Исключение и возврат могли произойти до обработки первого сигнала.
    update = Wire.direct_group_changed(id, group)

    if previous && previous != (group && group.join_id),
      do: send(self(), {:direct_call_ended, id})

    if group && previous != group.join_id do
      if view = Kitsulan.Direct.Server.call_view(id),
        do:
          send(self(), {:group_event, id, group.join_id, {:direct_call, group_view(view, group)}})
    end

    if previous && group && previous != group.join_id,
      do: emit_all(state, [Wire.direct_group_changed(id, nil), update]),
      else: emit(state, update)
  end

  def handle_info({:group_event, id, join_id, event}, state) do
    if Kitsulan.Direct.GroupChat.current?(id, state.user.id, join_id),
      do: handle_info(event, state),
      else: {:noreply, state}
  end

  # Писатели с разных узлов могут оповестить сессии в обратном порядке.
  def handle_info({:direct_pins_updated, version, ids}, state) do
    if version > state.direct_pins_version do
      emit(%{state | direct_pins_version: version}, Wire.direct_pins_updated(ids))
    else
      {:noreply, state}
    end
  end

  def handle_info({:direct_channel_closed, channel_id}, state) do
    emit(
      %{state | direct: Map.delete(state.direct, channel_id)},
      Wire.direct_channel_closed(channel_id)
    )
  end

  def handle_info({:direct_channel_created, view}, state) do
    entry = %{peer_id: view.participant.peer_id, can_send: view.can_send}
    state = put_in(state.direct[view.participant.channel_id], entry)
    emit(state, Wire.direct_channel_created(view))
  end

  def handle_info({:direct_event, _channel_id, event}, state) do
    case Wire.guild_event(event, 0, state.user.id) do
      nil -> {:noreply, state}
      kind -> emit(state, kind)
    end
  end

  # Настройки аккаунта с этого или другого устройства — PubSub `user:<id>`.
  # Статус-текст (Р293) — и в Presence: другим он виден там. Без соединения
  # сессия скажет его, когда вернётся (`attach`).
  def handle_info({:user_settings_changed, setting}, state) do
    custom = Settings.custom_status(setting)

    if custom != state.custom_status and state.connection,
      do: Presence.put_custom_status(state.user.id, custom)

    {state, updates} = refresh_direct(state, :all)
    emit_all(%{state | custom_status: custom}, [Wire.user_settings_updated(setting) | updates])
  end

  # Способы входа изменились (код из приложения, ключи; Ш5.5а, Ш5.5) — PubSub `user:<id>`.
  def handle_info({:account_security_changed, security}, state),
    do: emit(state, Wire.account_security_updated(security))

  # Новое устройство вошло (Р317) — мимолётное, кроме самого нового устройства и сессии, которая
  # подтвердила вход с другого устройства.
  def handle_info({:new_login, login}, state) do
    if state.device_id not in [login.device.id, login.approved_by],
      do: ephemeral(state, Wire.new_login(login))

    {:noreply, state}
  end

  # Поток аккаунта дошёл до версии (Р87) — следом за событием изменения.
  def handle_info({:account_version, version}, state),
    do: emit(state, Wire.stream_version(:account, state.user.id, version))

  # Беда на сервере появилась или ушла (Р298) — только сессиям администраторов, мимолётное:
  # пропущенное придёт в `Synced`.
  def handle_info({:instance_health, problems}, state) do
    ephemeral(state, Wire.instance_health_updated(problems))
    {:noreply, state}
  end

  # Разовая команда только открытым соединениям. Не входит в буфер возобновления.
  def handle_info(:clients_reload, state) do
    ephemeral(state, Wire.clients_reload())
    {:noreply, state}
  end

  # На сервере новая сборка веб-клиента (Р279) — мимолётное: пропущенное придёт в `Synced`.
  def handle_info({:client_update, build, urgent}, state) do
    ephemeral(state, Wire.client_update(build, urgent))
    {:noreply, state}
  end

  # Главная инстанса изменилась (Ш5.4а): страница целиком несёт и версию.
  def handle_info({:instance_home, version, page}, state),
    do: emit(state, Wire.instance_home_updated(version, page))

  # --- Мимолётное от процессов гильдий ---

  def handle_info({:presence, user_id, _status}, %{connection: nil} = state),
    do: {:noreply, %{state | presence_stale: MapSet.put(state.presence_stale, user_id)}}

  # В пассивном режиме ненужное сейчас — копится, как без соединения (Р367).
  def handle_info({:presence, user_id, _status}, state) do
    with true <- presence?(state, user_id),
         {frame_kind, sent} <- presence_change(state, user_id) do
      ephemeral(state, frame_kind)
      {:noreply, %{state | presence_sent: sent}}
    else
      false -> {:noreply, %{state | presence_stale: MapSet.put(state.presence_stale, user_id)}}
      nil -> {:noreply, state}
    end
  end

  def handle_info({:typing, guild_id, channel_id, user_id, ttl_ms}, state) do
    if Passive.typing?(state.passive, channel_id),
      do: ephemeral(state, Wire.typing_started(guild_id, channel_id, user_id, ttl_ms))

    {:noreply, state}
  end

  def handle_info({:guild_counts, guild_id, members, online}, %{connection: nil} = state),
    do: {:noreply, put_in(state.counts_stale[guild_id], {members, online})}

  def handle_info({:guild_counts, guild_id, members, online}, state) do
    if Passive.counts?(state.passive, guild_id) do
      ephemeral(state, Wire.guild_counts(guild_id, members, online))
      {:noreply, state}
    else
      {:noreply, put_in(state.counts_stale[guild_id], {members, online})}
    end
  end

  def handle_info({:member_list, guild_id, _update}, %{connection: nil} = state),
    do:
      {:noreply, %{state | member_lists_missed: MapSet.put(state.member_lists_missed, guild_id)}}

  def handle_info({:member_list, guild_id, update}, state) do
    ephemeral(state, Wire.member_list_update(guild_id, update))
    {:noreply, state}
  end

  # Голос (Ш7) — мимолётное. Без соединения — запомнить гильдию: после `Resumed` её голос
  # придёт заново. Сказанное клиенту не меняется — по нему считаются уходы.
  def handle_info({:voice_state, view}, %{connection: nil} = state),
    do: {:noreply, voice_stale(state, view)}

  # В пассивном режиме голос чужого сообщества копится; стало нужно — его голос целиком.
  def handle_info({:voice_state, view}, state) do
    cond do
      not voice?(state, view) ->
        {:noreply, voice_stale(state, view)}

      Map.has_key?(state.voice_stale, view.guild_id) ->
        {kinds, state} = voice_resync(state, [view.guild_id])
        Enum.each(kinds, &ephemeral(state, &1))
        {:noreply, state}

      true ->
        ephemeral(state, Wire.voice_state_updated(view))
        {:noreply, voice_seen(state, view)}
    end
  end

  def handle_info({:voice_server, info}, state) do
    ephemeral(state, Wire.voice_server_updated(info))
    {:noreply, state}
  end

  # Журнал зашифрованного звонка (Ш7д) — мимолётное. Без соединения — ничего: после разрыва клиент
  # сам догоняет журнал (`voice.v1.GetCallChain`).
  def handle_info({:call_chain, _view}, %{connection: nil} = state), do: {:noreply, state}

  def handle_info({:call_chain, view}, state) do
    ephemeral(state, Wire.call_chain_updated(view))
    {:noreply, state}
  end

  # Звонок в личном канале (Р283) — мимолётное. Без соединения — запомнить канал: после
  # `Resumed` звонок придёт заново целиком (список голоса в нём полный).
  def handle_info({:direct_voice_state, channel_id, _view}, %{connection: nil} = state),
    do: {:noreply, call_stale(state, channel_id)}

  def handle_info({:direct_voice_state, _channel_id, view}, state) do
    ephemeral(state, Wire.voice_state_updated(view))
    {:noreply, state}
  end

  def handle_info({:direct_call, view}, %{connection: nil} = state),
    do: {:noreply, call_stale(state, view.channel_id)}

  def handle_info({:direct_call, view}, state) do
    ephemeral(state, Wire.direct_call_updated(view))
    {:noreply, state}
  end

  def handle_info({:direct_call_ended, channel_id}, %{connection: nil} = state),
    do: {:noreply, call_stale(state, channel_id)}

  def handle_info({:direct_call_ended, channel_id}, state) do
    ephemeral(state, Wire.direct_call_ended(channel_id))
    {:noreply, state}
  end

  def handle_info(:device_revoked, state) do
    close(state, 4009, "устройство отозвано")
    {:stop, :normal, state}
  end

  # Соединение ушло — ждём Resume в пределах окна.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{connection_ref: ref} = state) do
    :ok = Presence.disconnect(state.user.id, self())
    timer = Process.send_after(self(), :resume_expired, setting(:resume_window_ms))
    {:noreply, %{state | connection: nil, connection_ref: nil, detach_timer: timer}}
  end

  # Presence перезапустился и всё забыл — заявить статус заново.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{presence_ref: ref} = state) do
    Process.send_after(self(), :presence_restarted, 100)
    {:noreply, %{state | presence_ref: nil}}
  end

  # Процесс гильдии ушёл (сбой, перезапуск) — переподписка со свежим снимком.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Enum.find(state.guilds, fn {_id, guild_ref} -> guild_ref == ref end) do
      {guild_id, _} ->
        Process.send_after(self(), {:resubscribe, guild_id}, 200)
        {:noreply, %{state | guilds: Map.delete(state.guilds, guild_id)}}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info({:resubscribe, guild_id}, state) do
    case subscribe(state, guild_id) do
      {:ok, snapshot, state} ->
        # Списки участников ушли вместе с процессом гильдии — подписаться заново.
        with {:ok, {channel_id, ranges, row_ops}} <- Map.fetch(state.member_lists, guild_id),
             do:
               GuildServer.subscribe_member_list(
                 guild_id,
                 self(),
                 channel_id,
                 ranges,
                 true,
                 row_ops
               )

        # И ветки (Р360).
        with {:ok, {active, thread_ids}} <- Map.fetch(state.thread_subs, guild_id),
             do: GuildServer.subscribe_threads(guild_id, self(), active, thread_ids)

        emit(state, Wire.guild_created(Wire.guild_snapshot(snapshot)))

      {:error, state} ->
        emit(state, Wire.guild_gone(guild_id, false))
    end
  end

  def handle_info(:presence_restarted, state) do
    # Ещё не поднялся — монитор сразу пришлёт DOWN, и попытка повторится.
    state = %{state | presence_ref: Process.monitor(Presence)}

    try do
      if state.connection,
        do: Presence.set(state.user.id, self(), state.status, state.mobile, state.custom_status)
    catch
      :exit, _ -> :ok
    end

    {:noreply, state}
  end

  def handle_info(:resume_expired, %{connection: nil} = state), do: {:stop, :normal, state}
  def handle_info(:resume_expired, state), do: {:noreply, state}

  # Головы каналов (Р367): без соединения — ждут `Resumed`.
  def handle_info(:heads, state) do
    state = %{state | heads_timer: nil}
    {heads, state} = if state.connection, do: heads_frames(state), else: {[], state}
    push(state, heads)
    {:noreply, state}
  end

  defp drop_visit(state) do
    if state.visit_timer, do: Process.cancel_timer(state.visit_timer)
    Phoenix.PubSub.unsubscribe(Kitsulan.PubSub, Visit.topic(state.visit.guild.id))
    %{state | visit: nil, visit_timer: nil}
  end

  defp refresh_visit(%{connection: nil} = state, _), do: state

  defp refresh_visit(state, mode) do
    view = Visit.current(state.user.id)
    previous = state.visit
    old_id = previous && previous.guild.id
    new_id = view && view.guild.id

    state =
      if old_id && old_id != new_id do
        ephemeral(state, Wire.visit_end(old_id))
        drop_visit(state)
      else
        state
      end

    if view do
      if new_id != old_id, do: Phoenix.PubSub.subscribe(Kitsulan.PubSub, Visit.topic(new_id))

      if mode == :resume or (mode == :changed and previous != view),
        do: ephemeral(state, Wire.visit_open(view))

      if state.visit_timer, do: Process.cancel_timer(state.visit_timer)

      left =
        DateTime.diff(
          DateTime.add(view.visit.started_at, Visit.ttl(), :second),
          DateTime.utc_now(),
          :millisecond
        )

      timer = Process.send_after(self(), :visit_changed, max(1, min(30_000, left)))
      %{state | visit: view, visit_timer: timer}
    else
      state
    end
  end

  # --- Внутреннее ---

  defp guild_event(state, guild_id, event) do
    kinds = List.wrap(Wire.guild_event(event, guild_id, state.user.id))

    # Собеседник вступил в гильдию или ушёл, сообщество запретило или разрешило личные сообщения (Р364) — могла
    # смениться общая гильдия.
    {state, updates} =
      case event do
        {:member_added, member, _user} -> refresh_direct(state, [member.user_id])
        {:member_removed, user_id} -> refresh_direct(state, [user_id])
        :direct_rules_changed -> refresh_direct(state, :all)
        _ -> {state, []}
      end

    emit_all(state, kinds ++ updates)
  end

  # Структуру сообщества слать, если у клиента другая версия (Р86) или своё
  # участие изменилось позже присланной версии аккаунта: роли меняют, какие
  # каналы видны.
  defp structure_stale?(snapshot, known) do
    Map.get(known.guilds, snapshot.guild.id) != snapshot.guild.version or
      snapshot.self_member.version > known.account_version
  end

  # Лобби — своей версией (Р169): страница, только если у клиента другая.
  defp lobby_stale?(snapshot, known),
    do: Map.get(known.lobbies, snapshot.guild.id, 0) != snapshot.lobby.version

  defp subscribe(state, guild_id) do
    case GuildServer.subscribe(guild_id, self(), state.user.id) do
      {:ok, guild_pid, snapshot} ->
        ref = Process.monitor(guild_pid)
        state = voice_known(state, guild_id, snapshot.voice_states)
        passive = Passive.snapshot(state.passive, snapshot)
        {:ok, snapshot, %{state | guilds: Map.put(state.guilds, guild_id, ref), passive: passive}}

      {:error, _} ->
        {:error, state}
    end
  end

  defp forget_guild(state, guild_id) do
    state = %{
      state
      | counts_stale: Map.delete(state.counts_stale, guild_id),
        voice_sent:
          Map.reject(state.voice_sent, fn {_id, {guild, _user}} -> guild == guild_id end),
        voice_stale: Map.delete(state.voice_stale, guild_id),
        member_lists: Map.delete(state.member_lists, guild_id),
        member_lists_missed: MapSet.delete(state.member_lists_missed, guild_id),
        thread_subs: Map.delete(state.thread_subs, guild_id),
        passive: Passive.forget(state.passive, guild_id),
        heads: Map.reject(state.heads, fn {_channel, guild} -> guild == guild_id end),
        watching: Map.delete(state.watching, guild_id)
    }

    case Map.pop(state.guilds, guild_id) do
      {nil, _} ->
        state

      {ref, guilds} ->
        Process.demonitor(ref, [:flush])
        %{state | guilds: guilds}
    end
  end

  # Строки потока аккаунта новее `since` (Р87) и люди за ними — объект не
  # позже своего id (Р20). С нуля — всё; снятые блокировки тогда не нужны.
  defp personal(user_id, since, direct, notifications) do
    friendships = Relationships.Friends.list(user_id)
    blocks = Relationships.blocks_since(user_id, since)

    # Дружба не меняет версию участника диалога. При дельте повторяем каналы
    # друзей и недоступные каналы, чтобы обновить can_send и после удаления.
    changed = MapSet.new(blocks, & &1.blocked_id)

    changed =
      Enum.reduce(friendships, changed, fn
        %{state: :friend, user_id: id}, ids -> MapSet.put(ids, id)
        _, ids -> ids
      end)

    direct =
      Enum.filter(direct, fn view ->
        since == 0 or view.participant.version > since or not view.can_send or
          MapSet.member?(changed, view.participant.peer_id)
      end)

    people =
      Enum.map(friendships, & &1.user_id) ++
        Enum.map(blocks, & &1.blocked_id) ++ Enum.map(direct, & &1.participant.peer_id)

    user_settings = Settings.user_settings(user_id)

    %{
      notifications: Enum.filter(notifications, &(&1.version > since)),
      user_settings: if(since == 0 or user_settings.version > since, do: user_settings),
      blocks: blocks,
      friendships: friendships,
      user_notes: Kitsulan.Identity.UserNotes.list(user_id),
      direct: direct,
      users: Messages.Store.users(List.delete(Enum.uniq(people), user_id)),
      # Способы входа: код из приложения (Ш5.5а) и ключи (Ш5.5) — всегда, видно только самому
      # человеку.
      security: Kitsulan.Identity.security(user_id)
    }
  end

  # Пересчитать `can_send` личных каналов с этими собеседниками (или со всеми)
  # и вернуть DirectChannelUpdated для изменившихся.
  defp refresh_direct(state, peers) do
    # `can_send` всех затронутых собеседников — одним запросом (Р311 шаг 5).
    fresh =
      Kitsulan.Direct.can_send_many(
        state.user.id,
        for(
          {_, entry} <- state.direct,
          peers == :all or entry.peer_id in peers,
          do: entry.peer_id
        )
      )

    Enum.reduce(state.direct, {state, []}, fn {channel_id, entry}, {state, updates} ->
      if peers == :all or entry.peer_id in peers do
        can_send = Map.fetch!(fresh, entry.peer_id)

        if can_send == entry.can_send do
          {state, updates}
        else
          state = put_in(state.direct[channel_id].can_send, can_send)
          {state, updates ++ [Wire.direct_channel_updated(channel_id, entry.peer_id, can_send)]}
        end
      else
        {state, updates}
      end
    end)
  end

  defp emit_all(state, []), do: {:noreply, state}

  defp emit_all(state, [kind | rest]) do
    case emit(state, kind) do
      {:noreply, state} -> emit_all(state, rest)
      stop -> stop
    end
  end

  defp watch_friend(id, old, %{state: :friend}) do
    unless match?(%{state: :friend}, old),
      do: Phoenix.PubSub.subscribe(Kitsulan.PubSub, Presence.friend_topic(id))

    send(self(), {:friend_presence, id})
  end

  defp watch_friend(id, %{state: :friend}, _),
    do: Phoenix.PubSub.unsubscribe(Kitsulan.PubSub, Presence.friend_topic(id))

  defp watch_friend(_, _, _), do: :ok

  # Присутствие пользователя — текущее, из Presence (сообщение гильдии могло
  # устареть); `nil` — клиент его уже знает.
  defp presence_change(state, user_id) do
    current = Presence.current(user_id)

    if Map.get(state.presence_sent, user_id, {:offline, false, nil}) == current,
      do: nil,
      else:
        {Wire.presence_updated(user_id, current), remember(state.presence_sent, user_id, current)}
  end

  defp remember(sent, user_id, {:offline, _mobile, _custom}), do: Map.delete(sent, user_id)
  defp remember(sent, user_id, presence), do: Map.put(sent, user_id, presence)

  # Накопленное без соединения — кадрами после `Resumed`; в пассивном режиме — только то, что
  # клиенту нужно сейчас, остальное копится дальше (Р367).
  defp flush_stale(state) do
    {users, kept_users} = Enum.split_with(state.presence_stale, &presence?(state, &1))

    {presence, sent} =
      Enum.flat_map_reduce(users, state.presence_sent, fn user_id, sent ->
        case presence_change(%{state | presence_sent: sent}, user_id) do
          nil -> {[], sent}
          {kind, sent} -> {[kind], sent}
        end
      end)

    {counts, kept_counts} =
      Map.split_with(state.counts_stale, fn {guild_id, _} ->
        Passive.counts?(state.passive, guild_id)
      end)

    counts = for {guild_id, {m, o}} <- counts, do: Wire.guild_counts(guild_id, m, o)
    own = own_voice(state)

    voice_guilds =
      for {guild_id, own_event} <- state.voice_stale,
          own_event or Passive.voice?(state.passive, guild_id, own),
          do: guild_id

    {voice, state} = voice_resync(state, voice_guilds)
    calls = calls_resync(state)

    frames =
      for kind <- presence ++ counts ++ voice ++ calls, do: Wire.encode(Wire.event(0, kind))

    {frames,
     %{
       state
       | presence_sent: sent,
         presence_stale: MapSet.new(kept_users),
         counts_stale: kept_counts,
         calls_stale: MapSet.new()
     }}
  end

  # Накопленное, что теперь нужно, — соединению сразу.
  defp push_stale(%{connection: nil} = state), do: state

  defp push_stale(state) do
    {frames, state} = flush_stale(state)
    push(state, frames)
    state
  end

  defp push(%{connection: nil}, _frames), do: :ok
  defp push(state, frames), do: Enum.each(frames, &send(state.connection, {:push, &1}))

  # Присутствие нужно клиенту сейчас: не пассивный режим, сам, слежка или собеседник личного канала.
  defp presence?(%{passive: %{on: false}}, _user_id), do: true

  defp presence?(state, user_id) do
    user_id == state.user.id or match?(%{state: :friend}, state.friendships[user_id]) or
      Enum.any?(state.watching, fn {_guild, users} -> MapSet.member?(users, user_id) end) or
      Enum.any?(state.direct, fn {_channel, entry} -> entry.peer_id == user_id end)
  end

  # Голос нужен клиенту сейчас: свой — всегда, чужой — по режиму (Р367).
  defp voice?(state, view),
    do:
      view.user_id == state.user.id or
        Passive.voice?(state.passive, view.guild_id, own_voice(state))

  # Сообщества, где голос самого получателя.
  defp own_voice(state) do
    user_id = state.user.id
    for {_id, {guild_id, ^user_id}} <- state.voice_sent, into: MapSet.new(), do: guild_id
  end

  # --- Головы каналов (Р367) ---

  defp add_head(state, guild_id, channel_id) do
    state = %{state | heads: Map.put(state.heads, channel_id, guild_id)}

    if state.heads_timer,
      do: state,
      else: %{state | heads_timer: Process.send_after(self(), :heads, heads_delay(state))}
  end

  # Не чаще раза в `heads_interval_ms`: после затишья — сразу.
  defp heads_delay(%{heads_at: nil}), do: 0

  defp heads_delay(state),
    do: max(0, state.heads_at + setting(:heads_interval_ms) - System.monotonic_time(:millisecond))

  # Кадр голов на момент отправки: правки и удаления сдвигают голову назад — её знает только запись.
  defp heads_frames(%{heads: heads} = state) when map_size(heads) == 0, do: {[], state}

  defp heads_frames(state) do
    rows = ReadStates.heads(Map.keys(state.heads))

    heads =
      for {channel_id, guild_id} <- Enum.sort(state.heads),
          head = rows[channel_id],
          head != nil,
          do: {guild_id, head}

    frame = Wire.encode(Wire.event(0, Wire.channel_heads(heads)))
    {[frame], %{state | heads: %{}, heads_at: System.monotonic_time(:millisecond)}}
  end

  defp call_stale(state, channel_id),
    do: %{state | calls_stale: MapSet.put(state.calls_stale, channel_id)}

  # Звонки, чьи события пропали: идёт — целиком, нет — конец.
  defp group_view(%{message_id: id} = view, %{history_floor: first}) when id < first,
    do: %{view | message_id: 0}

  defp group_view(view, _), do: view

  defp calls_resync(state) do
    for channel_id <- state.calls_stale do
      view = Kitsulan.Direct.Server.call_view(channel_id)

      cond do
        is_nil(view) ->
          Wire.direct_call_ended(channel_id)

        Map.has_key?(state.direct, channel_id) ->
          Wire.direct_call_updated(view)

        true ->
          case Kitsulan.Direct.Groups.list(state.user.id, channel_id) do
            [group] -> Wire.direct_call_updated(group_view(view, group))
            _ -> Wire.direct_call_ended(channel_id)
          end
      end
    end
  end

  # --- Голос (Ш7) ---

  # Снимок гильдии: кто в голосе — сказано заново.
  defp voice_known(state, guild_id, views) do
    sent = Map.reject(state.voice_sent, fn {_id, {guild, _user}} -> guild == guild_id end)
    Enum.reduce(views, %{state | voice_sent: sent}, &voice_seen(&2, &1))
  end

  # Голос гильдии прошёл мимо клиента; свой (с другого устройства) нужен ему в любом режиме.
  defp voice_stale(state, view) do
    own = view.user_id == state.user.id
    %{state | voice_stale: Map.update(state.voice_stale, view.guild_id, own, &(&1 or own))}
  end

  defp voice_seen(state, %{channel_id: 0} = view),
    do: %{state | voice_sent: Map.delete(state.voice_sent, view.connection_id)}

  defp voice_seen(state, view),
    do: put_in(state.voice_sent[view.connection_id], {view.guild_id, view.user_id})

  # После `Resumed` и в пассивном режиме, когда стало нужно: голос гильдий, чьи события пропали, —
  # текущий, и уходы тех, кого клиент ещё считает в голосе.
  defp voice_resync(state, guild_ids) do
    state = %{state | voice_stale: Map.drop(state.voice_stale, guild_ids)}

    Enum.flat_map_reduce(guild_ids, state, fn guild_id, state ->
      current = GuildServer.voice_states(guild_id, state.user.id)
      ids = MapSet.new(current, & &1.connection_id)

      gone =
        for {id, {^guild_id, user_id}} <- state.voice_sent, not MapSet.member?(ids, id) do
          Wire.voice_state_updated(Wire.voice_left(guild_id, user_id, id))
        end

      {gone ++ Enum.map(current, &Wire.voice_state_updated/1),
       voice_known(state, guild_id, current)}
    end)
  end

  # Мимолётное: seq 0, мимо буфера; без соединения — пропадает.
  defp ephemeral(%{connection: nil}, _kind), do: :ok

  defp ephemeral(%{connection: connection}, kind),
    do: send(connection, {:push, Wire.encode(Wire.event(0, kind))})

  # Долговечное событие: seq, буфер, кадр соединению.
  defp emit(state, kind) do
    seq = state.seq + 1
    frame = Wire.encode(Wire.event(seq, kind))

    state = %{
      state
      | seq: seq,
        buffer: :queue.in({seq, frame}, state.buffer),
        buffer_count: state.buffer_count + 1,
        buffer_bytes: state.buffer_bytes + byte_size(frame)
    }

    if state.buffer_count > setting(:max_buffer_events) or
         state.buffer_bytes > setting(:max_buffer_bytes) do
      Logger.info("сессия #{Base.encode16(state.id)}: буфер переполнен, закрываю")
      close(state, 4000, "буфер повтора переполнен")
      {:stop, :normal, state}
    else
      if state.connection, do: send(state.connection, {:push, frame})
      {:noreply, state}
    end
  end

  defp close(%{connection: nil}, _code, _reason), do: :ok

  defp close(%{connection: connection}, code, reason),
    do: send(connection, {:close, code, reason})

  defp trim(state, seq) do
    case :queue.peek(state.buffer) do
      {:value, {first, frame}} when first <= seq ->
        trim(
          %{
            state
            | buffer: :queue.drop(state.buffer),
              buffer_count: state.buffer_count - 1,
              buffer_bytes: state.buffer_bytes - byte_size(frame)
          },
          seq
        )

      _ ->
        state
    end
  end

  defp oldest_buffered(state) do
    case :queue.peek(state.buffer) do
      {:value, {first, _}} -> first
      :empty -> state.seq + 1
    end
  end

  defp setting(key) do
    Application.get_env(:kitsulan, :gateway, [])
    |> Keyword.get(
      key,
      Map.fetch!(
        %{
          resume_window_ms: 120_000,
          max_buffer_events: 2_000,
          max_buffer_bytes: 4 * 1024 * 1024,
          heads_interval_ms: 10_000
        },
        key
      )
    )
  end
end
