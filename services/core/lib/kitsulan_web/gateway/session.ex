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
  """

  use GenServer, restart: :temporary

  require Logger

  alias Kitsulan.{Guilds, Presence, Relationships, Settings}
  alias Kitsulan.Guilds.Members
  alias Kitsulan.Guilds.Server, as: GuildServer
  alias Kitsulan.Messages
  alias Kitsulan.Messages.ReadStates
  alias KitsulanWeb.Gateway.Wire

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
    status: :online,
    seq: 0,
    buffer: :queue.new(),
    buffer_count: 0,
    buffer_bytes: 0,
    # guild_id => ref наблюдения за процессом гильдии
    guilds: %{},
    # Что клиент знает о присутствии: user_id => статус; нет ключа — не в сети.
    presence_sent: %{},
    # Без соединения: чьи статусы могли измениться и последние счётчики гильдий.
    presence_stale: MapSet.new(),
    counts_stale: %{},
    # Видимые личные каналы: channel_id => %{peer_id, can_send} — для
    # DirectChannelUpdated, когда меняются общие гильдии или блокировки.
    direct: %{},
    # Чей профиль клиенту уже сказан: user_id => updated_at. Одно изменение
    # приходит от каждой общей гильдии, клиенту — одно, и не старее сказанного.
    users_sent: %{},
    # Последняя подписка на список участников: guild_id => {channel_id, ranges} —
    # повторить, если процесс гильдии перезапустился (Р76).
    member_lists: %{},
    # Гильдии, чьи обновления списка ушли в никуда без соединения: следующая
    # подписка клиента получит все диапазоны заново.
    member_lists_missed: MapSet.new()
  ]

  # --- Входы для соединения ---

  @doc "Новая сессия для `Identify`: статус, подписки и кадр `Ready`."
  @spec start(Kitsulan.Identity.User.t(), Kitsulan.Identity.Device.t(), pid(), Presence.status()) ::
          {:ok, pid(), binary()} | {:error, term()}
  def start(user, device, connection, status) do
    id = :crypto.strong_rand_bytes(16)
    args = %{id: id, user: user, device_id: device.id, connection: connection, status: status}

    with {:ok, pid} <- DynamicSupervisor.start_child(@supervisor, {__MODULE__, args}) do
      {:ok, pid, GenServer.call(pid, :ready, 30_000)}
    end
  end

  @spec lookup(binary()) :: {:ok, pid()} | :error
  def lookup(id) do
    case Registry.lookup(@registry, id) do
      [{pid, _}] -> {:ok, pid}
      [] -> :error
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

  @doc "`SubscribeMemberList`: ответы — `MemberListUpdate`."
  def subscribe_member_list(session, guild_id, channel_id, ranges),
    do: GenServer.cast(session, {:member_list, guild_id, channel_id, ranges})

  @doc "`RequestMembers`: ответ — `MembersChunk` текущему соединению."
  def request_members(session, %{} = request),
    do: GenServer.cast(session, {:request_members, request})

  def start_link(args),
    do: GenServer.start_link(__MODULE__, args, name: {:via, Registry, {@registry, args.id}})

  # --- GenServer ---

  @impl true
  def init(args) do
    Phoenix.PubSub.subscribe(Kitsulan.PubSub, "user:#{args.user.id}")
    Phoenix.PubSub.subscribe(Kitsulan.PubSub, "device:#{args.device_id}")

    {:ok,
     %__MODULE__{
       id: args.id,
       user: args.user,
       device_id: args.device_id,
       connection: args.connection,
       connection_ref: Process.monitor(args.connection),
       presence_ref: Process.monitor(Presence),
       status: args.status
     }}
  end

  @impl true
  def handle_call(:ready, _from, state) do
    # Статус — до подписок: запущенные гильдии разошлют его, а запускаемые
    # подписками прочтут уже из Presence.
    :ok = Presence.set(state.user.id, self(), state.status)

    {snapshots, state} =
      Enum.flat_map_reduce(Guilds.member_guild_ids(state.user.id), state, fn guild_id, state ->
        case subscribe(state, guild_id) do
          {:ok, snapshot, state} -> {[snapshot], state}
          {:error, state} -> {[], state}
        end
      end)

    personal = personal(state.user.id)

    read_states =
      Enum.flat_map(snapshots, &read_states(&1, state.user.id)) ++
        Enum.map(personal.direct, &direct_read_state(&1, state.user.id))

    frame =
      Wire.ready(
        state.id,
        state.user,
        Enum.map(snapshots, &Wire.guild_snapshot/1),
        read_states,
        personal
      )

    direct =
      Map.new(personal.direct, fn view ->
        {view.participant.channel_id,
         %{peer_id: view.participant.peer_id, can_send: view.can_send}}
      end)

    {:reply, Wire.encode(frame), %{state | direct: direct}}
  end

  def handle_call({:attach, _connection, _last_seq, device_id}, _from, %{device_id: own} = state)
      when device_id != own,
      do: {:reply, {:error, :foreign}, state}

  def handle_call({:attach, _connection, last_seq, _device_id}, _from, %{seq: seq} = state)
      when last_seq > seq,
      do: {:reply, {:error, :invalid_seq}, state}

  def handle_call({:attach, connection, last_seq, _device_id}, _from, state) do
    if last_seq + 1 < oldest_buffered(state) do
      {:reply, {:error, :expired}, state}
    else
      if state.connection_ref, do: Process.demonitor(state.connection_ref, [:flush])
      if state.detach_timer, do: Process.cancel_timer(state.detach_timer)

      frames = for {seq, frame} <- :queue.to_list(state.buffer), seq > last_seq, do: frame
      :ok = Presence.set(state.user.id, self(), state.status)
      {ephemeral, state} = flush_stale(state)

      {:reply, {:ok, frames ++ ephemeral},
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
    :ok = Presence.set(state.user.id, self(), status)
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
    if Map.has_key?(state.guilds, guild_id), do: GuildServer.watch(guild_id, self(), user_ids)
    {:noreply, state}
  end

  def handle_cast({:member_list, guild_id, channel_id, ranges}, state) do
    if Map.has_key?(state.guilds, guild_id) do
      reset? = MapSet.member?(state.member_lists_missed, guild_id)
      GuildServer.subscribe_member_list(guild_id, self(), channel_id, ranges, reset?)

      member_lists =
        if ranges == [],
          do: Map.delete(state.member_lists, guild_id),
          else: Map.put(state.member_lists, guild_id, {channel_id, ranges})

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

  def handle_cast({:request_members, request}, state) do
    # Не участник — пустой ответ: клиент ждёт кусок со своим nonce.
    rows =
      case members_for(request, state.user.id) do
        {:ok, rows} -> rows
        {:error, _} -> []
      end

    sent =
      Enum.reduce(rows, state.presence_sent, fn row, sent ->
        remember(sent, row.user.id, row.status)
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
  def handle_info({:guild_event, guild_id, {:guild_deleted, _} = event}, state) do
    state = forget_guild(state, guild_id)
    emit(state, Wire.guild_event(event, guild_id, state.user.id))
  end

  def handle_info({:guild_event, guild_id, event}, state) do
    kinds = List.wrap(Wire.guild_event(event, guild_id, state.user.id))

    # Собеседник вступил в гильдию или ушёл — могла смениться общая гильдия.
    {state, updates} =
      case event do
        {:member_added, member, _user} -> refresh_direct(state, [member.user_id])
        {:member_removed, user_id} -> refresh_direct(state, [user_id])
        _ -> {state, []}
      end

    emit_all(state, kinds ++ updates)
  end

  def handle_info({:guild_snapshot, _guild_id, snapshot}, state) do
    emit(state, Wire.guild_created(Wire.guild_snapshot(snapshot)))
  end

  def handle_info({:guild_removed, guild_id}, state) do
    {state, updates} = state |> forget_guild(guild_id) |> refresh_direct(:all)
    emit_all(state, [Wire.guild_gone(guild_id, false) | updates])
  end

  def handle_info({:joined_guild, guild_id}, state) do
    if Map.has_key?(state.guilds, guild_id) do
      {:noreply, state}
    else
      case subscribe(state, guild_id) do
        {:ok, snapshot, state} ->
          {state, updates} = refresh_direct(state, :all)
          emit_all(state, [Wire.guild_created(Wire.guild_snapshot(snapshot)) | updates])

        {:error, state} ->
          {:noreply, state}
      end
    end
  end

  def handle_info({:read_state_changed, guild_id, channel_id}, state) do
    case Messages.read_state(guild_id, state.user.id, channel_id) do
      {:ok, view} -> emit(state, Wire.read_state_updated(view))
      {:error, _} -> {:noreply, state}
    end
  end

  def handle_info({:notification_settings_updated, setting}, state),
    do: emit(state, Wire.notification_settings_updated(setting))

  # Блокировка с этого или другого устройства — только тому, кто блокирует.
  # Профиль изменился (Kitsulan.Profiles) — от процессов гильдий и PubSub `user:<id>`.
  def handle_info({:user_updated, user}, state) do
    sent = Map.get(state.users_sent, user.id)

    if sent != nil and DateTime.compare(user.updated_at, sent) != :gt do
      {:noreply, state}
    else
      state = %{state | users_sent: Map.put(state.users_sent, user.id, user.updated_at)}
      state = if user.id == state.user.id, do: %{state | user: user}, else: state
      emit(state, Wire.user_updated(user))
    end
  end

  def handle_info({:block_changed, block}, state) do
    {state, updates} = refresh_direct(state, [block.blocked_id])
    emit_all(state, [Wire.block_updated(block) | updates])
  end

  # --- Личные каналы (Ш4б) — от процессов каналов через PubSub `user:<id>` ---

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
  def handle_info({:user_settings_changed, setting}, state),
    do: emit(state, Wire.user_settings_updated(setting))

  # Поток аккаунта дошёл до версии (Р87) — следом за событием изменения.
  def handle_info({:account_version, version}, state),
    do: emit(state, Wire.stream_version(:account, state.user.id, version))

  # --- Мимолётное от процессов гильдий ---

  def handle_info({:presence, user_id, _status}, %{connection: nil} = state),
    do: {:noreply, %{state | presence_stale: MapSet.put(state.presence_stale, user_id)}}

  def handle_info({:presence, user_id, _status}, state) do
    case presence_change(state, user_id) do
      nil ->
        {:noreply, state}

      {frame_kind, sent} ->
        ephemeral(state, frame_kind)
        {:noreply, %{state | presence_sent: sent}}
    end
  end

  def handle_info({:typing, guild_id, channel_id, user_id, ttl_ms}, state) do
    ephemeral(state, Wire.typing_started(guild_id, channel_id, user_id, ttl_ms))
    {:noreply, state}
  end

  def handle_info({:guild_counts, guild_id, members, online}, %{connection: nil} = state),
    do: {:noreply, put_in(state.counts_stale[guild_id], {members, online})}

  def handle_info({:guild_counts, guild_id, members, online}, state) do
    ephemeral(state, Wire.guild_counts(guild_id, members, online))
    {:noreply, state}
  end

  def handle_info({:member_list, guild_id, _update}, %{connection: nil} = state),
    do:
      {:noreply, %{state | member_lists_missed: MapSet.put(state.member_lists_missed, guild_id)}}

  def handle_info({:member_list, guild_id, update}, state) do
    ephemeral(state, Wire.member_list_update(guild_id, update))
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
        with {:ok, {channel_id, ranges}} <- Map.fetch(state.member_lists, guild_id),
             do: GuildServer.subscribe_member_list(guild_id, self(), channel_id, ranges, true)

        emit(state, Wire.guild_created(Wire.guild_snapshot(snapshot)))

      {:error, state} ->
        emit(state, Wire.guild_gone(guild_id, false))
    end
  end

  def handle_info(:presence_restarted, state) do
    # Ещё не поднялся — монитор сразу пришлёт DOWN, и попытка повторится.
    state = %{state | presence_ref: Process.monitor(Presence)}

    try do
      if state.connection, do: Presence.set(state.user.id, self(), state.status)
    catch
      :exit, _ -> :ok
    end

    {:noreply, state}
  end

  def handle_info(:resume_expired, %{connection: nil} = state), do: {:stop, :normal, state}
  def handle_info(:resume_expired, state), do: {:noreply, state}

  # --- Внутреннее ---

  defp subscribe(state, guild_id) do
    case GuildServer.subscribe(guild_id, self(), state.user.id) do
      {:ok, guild_pid, snapshot} ->
        ref = Process.monitor(guild_pid)
        {:ok, snapshot, %{state | guilds: Map.put(state.guilds, guild_id, ref)}}

      {:error, _} ->
        {:error, state}
    end
  end

  defp forget_guild(state, guild_id) do
    state = %{
      state
      | counts_stale: Map.delete(state.counts_stale, guild_id),
        member_lists: Map.delete(state.member_lists, guild_id),
        member_lists_missed: MapSet.delete(state.member_lists_missed, guild_id)
    }

    case Map.pop(state.guilds, guild_id) do
      {nil, _} ->
        state

      {ref, guilds} ->
        Process.demonitor(ref, [:flush])
        %{state | guilds: guilds}
    end
  end

  # Личное для `Ready`: настройки, блокировки и люди за ними — объект не
  # позже своего id (Р20).
  defp personal(user_id) do
    blocks = Relationships.blocks(user_id)
    direct = Kitsulan.Direct.list(user_id)
    people = Enum.map(blocks, & &1.blocked_id) ++ Enum.map(direct, & &1.participant.peer_id)

    %{
      notifications: Settings.notification_settings(user_id),
      user: Settings.user_settings(user_id),
      blocks: blocks,
      direct: direct,
      users: Messages.Store.users(Enum.uniq(people))
    }
  end

  defp direct_read_state(view, user_id) do
    user_id
    |> ReadStates.get(view.participant.channel_id, view.participant)
    |> ReadStates.view()
    |> Map.put(:guild_id, 0)
  end

  # Пересчитать `can_send` личных каналов с этими собеседниками (или со всеми)
  # и вернуть DirectChannelUpdated для изменившихся.
  defp refresh_direct(state, peers) do
    Enum.reduce(state.direct, {state, []}, fn {channel_id, entry}, {state, updates} ->
      if peers == :all or entry.peer_id in peers do
        can_send = Kitsulan.Direct.can_send?(state.user.id, entry.peer_id)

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

  defp read_states(snapshot, user_id) do
    for channel <- snapshot.channels, channel.kind == :text do
      user_id
      |> ReadStates.get(channel.id, snapshot.self_member)
      |> ReadStates.view()
      |> Map.put(:guild_id, snapshot.guild.id)
    end
  end

  # Статус пользователя — текущий, из Presence (сообщение гильдии могло
  # устареть); `nil` — клиент его уже знает.
  defp presence_change(state, user_id) do
    status = Presence.status(user_id)

    if Map.get(state.presence_sent, user_id, :offline) == status,
      do: nil,
      else:
        {Wire.presence_updated(user_id, status), remember(state.presence_sent, user_id, status)}
  end

  defp remember(sent, user_id, :offline), do: Map.delete(sent, user_id)
  defp remember(sent, user_id, status), do: Map.put(sent, user_id, status)

  # Накопленное без соединения — кадрами после `Resumed`.
  defp flush_stale(state) do
    {presence, sent} =
      Enum.flat_map_reduce(state.presence_stale, state.presence_sent, fn user_id, sent ->
        case presence_change(%{state | presence_sent: sent}, user_id) do
          nil -> {[], sent}
          {kind, sent} -> {[kind], sent}
        end
      end)

    counts = for {guild_id, {m, o}} <- state.counts_stale, do: Wire.guild_counts(guild_id, m, o)
    frames = for kind <- presence ++ counts, do: Wire.encode(Wire.event(0, kind))

    {frames, %{state | presence_sent: sent, presence_stale: MapSet.new(), counts_stale: %{}}}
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
        %{resume_window_ms: 120_000, max_buffer_events: 2_000, max_buffer_bytes: 4 * 1024 * 1024},
        key
      )
    )
  end
end
