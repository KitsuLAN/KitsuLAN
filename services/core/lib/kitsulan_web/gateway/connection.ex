defmodule KitsulanWeb.Gateway.Connection do
  @moduledoc """
  Соединение WebSocket шлюза (`WebSock`). Тонкая прослойка над сессией
  (`KitsulanWeb.Gateway.Session`): разбирает `ClientFrame`, ведёт пульс,
  закрывает соединение кодами `gateway.v1.CloseCode`.

  Порядок: `Hello` → `Identify` (новая сессия, `Ready`) или `Resume`
  (`Resumed` и пропущенные события) → события и пульс. Только бинарные
  кадры; один кадр WebSocket — один `ClientFrame`.

  Команды после входа (присутствие, «печатает…», участники) — в пределах
  `client_frames` за `client_frames_window_ms`. Сверх предела кадры
  отбрасываются, клиент один раз получает `RateLimited`; вдвое сверх —
  `RateLimited` и закрытие 4006. Пульс в предел не входит.
  """

  @behaviour WebSock

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.{Identity, Settings}
  alias KitsulanWeb.Connect.Context
  alias KitsulanWeb.Gateway.{Mutations, Session, Wire}
  alias KitsulanWeb.NumberRange

  @connections KitsulanWeb.Gateway.Connections

  defstruct [
    :session,
    :session_ref,
    :last_heartbeat,
    :interval,
    # Кто вошёл в сессию и откуда — контекст мутаций (Ш5.3г), как у Connect.
    :context,
    window_start: nil,
    window_used: 0
  ]

  @impl true
  def init(opts) do
    interval =
      Application.get_env(:kitsulan, :gateway, []) |> Keyword.get(:heartbeat_interval_ms, 30_000)

    schedule_check(interval)

    state = %__MODULE__{
      interval: interval,
      last_heartbeat: now(),
      context: %Context{remote_ip: Map.get(opts, :remote_ip, "")}
    }

    {:push, {:binary, Wire.encode(Wire.hello(interval))}, state}
  end

  @impl true
  def handle_in({data, opcode: :binary}, state) do
    case decode(data) do
      {:ok, %GW.ClientFrame{kind: kind}} ->
        received(kind, data)
        handle_frame(kind, state)

      :error ->
        close(4001, "кадр не разобрался", state)
    end
  end

  def handle_in({_data, opcode: :text}, state), do: close(4001, "только бинарные кадры", state)

  # --- Кадры клиента ---

  defp handle_frame({:heartbeat, %GW.Heartbeat{last_seq: seq}}, state) do
    if state.session, do: Session.ack(state.session, seq)
    {:push, {:binary, Wire.encode(Wire.heartbeat_ack())}, %{state | last_heartbeat: now()}}
  end

  defp handle_frame({:sync, _}, %{session: session} = state) when session != nil,
    do: close(4004, "уже вошли", state)

  defp handle_frame({:sync, %GW.Sync{} = sync}, state) do
    cond do
      sync.protocol_version != Wire.protocol_version() ->
        close(4008, "версия протокола не поддерживается", state)

      true ->
        case Identity.authenticate(sync.token) do
          {:ok, %{user: user, device: device}} ->
            if connection_allowed?(user),
              do: start_session(sync, user, device, state),
              else: close(4010, "слишком много соединений", state)

          :error ->
            close(4003, "токен не принят", state)
        end
    end
  end

  defp handle_frame({:resume, _}, %{session: session} = state) when session != nil,
    do: close(4004, "уже вошли", state)

  defp handle_frame({:resume, %GW.Resume{} = resume}, state) do
    with {:ok, %{user: user, device: device}} <- Identity.authenticate(resume.token),
         true <- connection_allowed?(user) || :too_many,
         {:ok, session} <- Session.lookup(resume.session_id) do
      case Session.attach(session, self(), resume.last_seq, device.id) do
        {:ok, frames} ->
          resume_event(:ok)
          state = enter(state, session, user, device)

          {:push, [{:binary, Wire.encode(Wire.resumed())} | Enum.map(frames, &{:binary, &1})],
           state}

        {:error, :invalid_seq} ->
          resume_event(:invalid_seq)
          close(4005, "такого seq у сессии не было", state)

        {:error, _expired_or_foreign} ->
          resume_event(:invalid)
          invalid_session(state)
      end
    else
      :too_many ->
        close(4010, "слишком много соединений", state)

      :error ->
        resume_event(:invalid)
        invalid_session(state)
    end
  end

  defp handle_frame(_other, %{session: nil} = state),
    do: close(4002, "сначала Sync или Resume", state)

  defp handle_frame({:update_presence, %GW.UpdatePresence{status: status}}, state) do
    limited(state, fn ->
      Session.update_presence(state.session, Wire.status_from_proto(status))
    end)
  end

  defp handle_frame({:start_typing, %GW.StartTyping{} = typing}, state) do
    limited(state, fn -> Session.typing(state.session, typing.guild_id, typing.channel_id) end)
  end

  defp handle_frame({:watch_presence, %GW.WatchPresence{} = watch}, state) do
    limited(state, fn -> Session.watch(state.session, watch.guild_id, watch.user_ids) end)
  end

  defp handle_frame({:subscribe_threads, %GW.SubscribeThreads{} = subscribe}, state) do
    limited(state, fn ->
      Session.subscribe_threads(
        state.session,
        subscribe.guild_id,
        subscribe.active,
        subscribe.member_list_thread_ids
      )
    end)
  end

  defp handle_frame({:subscribe_member_list, %GW.SubscribeMemberList{} = subscribe}, state) do
    ranges = Kitsulan.Guilds.MemberList.ranges(for r <- subscribe.ranges, do: {r.start, r.end})

    limited(state, fn ->
      Session.subscribe_member_list(
        state.session,
        subscribe.guild_id,
        subscribe.channel_id,
        ranges,
        subscribe.row_ops
      )
    end)
  end

  # Пассивный режим и фокус (Р367).
  defp handle_frame({:focus, %GW.Focus{} = focus}, state) do
    limited(state, fn ->
      Session.focus(state.session, focus.passive, focus.guild_id, focus.channel_ids)
    end)
  end

  # Голос (Ш7): вход, флаги, выход.
  defp handle_frame({:update_voice_state, %GW.UpdateVoiceState{} = voice}, state) do
    limited(state, fn ->
      Session.voice(state.session, %{
        guild_id: voice.guild_id,
        channel_id: voice.channel_id,
        connection_id: voice.connection_id,
        self_mute: voice.self_mute,
        self_deaf: voice.self_deaf,
        self_video: voice.self_video,
        self_stream: voice.self_stream,
        watching: voice.watching,
        e2e_block: voice.e2e_block,
        node_latencies:
          for(l <- voice.node_latencies, do: %{node_id: l.node_id, rtt_ms: l.rtt_ms})
      })
    end)
  end

  # Мутация (Ш5.3г): та же команда, что по HTTP, — в процессе соединения, по
  # порядку; ответ — сразу этому соединению. Частоту держат правила самих
  # команд, как у их вызовов по HTTP.
  defp handle_frame({:mutation, %GW.Mutation{} = mutation}, state) do
    result = Mutations.run(mutation, state.context)
    {:push, {:binary, Wire.encode(Wire.mutation_result(result))}, state}
  end

  defp handle_frame({:request_members, %GW.RequestMembers{} = request}, state) do
    limited(state, fn ->
      Session.request_members(state.session, %{
        guild_id: request.guild_id,
        query: request.query,
        limit: request.limit,
        user_ids: request.user_ids,
        nonce: request.nonce
      })
    end)
  end

  # Пустой кадр или вид из будущей версии — пропустить.
  defp handle_frame(_other, state), do: {:ok, state}

  # --- Сообщения процесса ---

  @impl true
  def handle_info({:push, frame}, state), do: {:push, {:binary, frame}, state}
  def handle_info({:close, code, reason}, state), do: close(code, reason, state)

  # Узел останавливается (`Kitsulan.Cluster.Drain`, Р343): клиенту — переподключиться через паузу.
  def handle_info({:drain, delay_ms}, state) do
    {:stop, :normal, {4000, "узел останавливается"},
     [{:binary, Wire.encode(Wire.reconnect(delay_ms))}], state}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{session_ref: ref} = state),
    do: close(4000, "сессия завершена", state)

  def handle_info(:check_heartbeat, state) do
    if now() - state.last_heartbeat > 2 * state.interval do
      close(4007, "нет пульса", state)
    else
      schedule_check(state.interval)
      {:ok, state}
    end
  end

  def handle_info(_message, state), do: {:ok, state}

  @impl true
  def terminate(_reason, _state), do: :ok

  # --- Внутреннее ---

  # Новая сессия для `Sync`: без статуса — с выбранным в настройках аккаунта (Р46);
  # версии потоков, которые у клиента уже есть (Ш5.3б).
  defp start_session(sync, user, device, state) do
    status =
      if sync.status == :PRESENCE_STATUS_UNSPECIFIED,
        do: Settings.chosen_presence(user.id),
        else: Wire.status_from_proto(sync.status)

    known = %{
      account_version: sync.account_version,
      guilds: Map.new(sync.guilds, &{&1.guild_id, &1.version}),
      lobbies: Map.new(sync.guilds, &{&1.guild_id, &1.lobby_version}),
      instance_version: sync.instance_version
    }

    # Клиент на телефоне — присутствие «с телефона» (29.11).
    mobile = match?(%{kind: :CLIENT_KIND_MOBILE}, sync.client)
    # Время Sync — сессия и её снимок Ready (метрики, Р339).
    {:ok, session, ready} =
      :telemetry.span([:kitsulan, :gateway, :sync], %{}, fn ->
        {Session.start(user, device, self(), status, known, %{
           mobile: mobile,
           passive: sync.passive
         }), %{}}
      end)

    {:push, {:binary, ready}, enter(state, session, user, device)}
  end

  # Соединение вошло в сессию: контекст мутаций и учёт соединений человека.
  defp enter(state, session, user, device) do
    Registry.register(@connections, user.id, nil)
    :ok = :pg.join(KitsulanWeb.Gateway.groups(), {:connections, user.id}, self())

    %{
      state
      | session: session,
        session_ref: Process.monitor(session),
        last_heartbeat: now(),
        context: %{state.context | user: user, device: device}
    }
  end

  # Предел соединений шлюза на человека (Р150): украденный токен или
  # зациклившийся клиент не откроют их без счёта. Счёт — по всему кластеру ядра (Р342, группа `:pg`);
  # запись уходит сама, когда процесс соединения завершается.
  defp connection_allowed?(user) do
    limit =
      Application.get_env(:kitsulan, :gateway, []) |> Keyword.get(:connections_per_user, 10)

    length(:pg.get_members(KitsulanWeb.Gateway.groups(), {:connections, user.id})) < limit
  end

  # Число вне предела контракта — тоже неразобранный кадр (KitsulanWeb.NumberRange).
  # Байты кадров клиента по видам — в телеметрию (Р367, замер трафика).
  defp received(kind, data) do
    name = if is_tuple(kind), do: elem(kind, 0), else: :unknown
    :telemetry.execute([:kitsulan, :gateway, :frame_in], %{bytes: byte_size(data)}, %{kind: name})
  end

  defp decode(data) do
    frame = GW.ClientFrame.decode(data)
    if NumberRange.check(frame) == :ok, do: {:ok, frame}, else: :error
  rescue
    Protobuf.DecodeError -> :error
  end

  # Фиксированное окно на соединение: в пределе — выполнить; первый кадр
  # сверх — RateLimited; вдвое сверх — RateLimited и закрытие.
  defp limited(state, action) do
    {limit, window_ms} = frame_limits()
    now = now()

    {start, used} =
      if state.window_start == nil or now - state.window_start >= window_ms,
        do: {now, 1},
        else: {state.window_start, state.window_used + 1}

    state = %{state | window_start: start, window_used: used}
    retry_after = max(start + window_ms - now, 1)

    cond do
      used <= limit ->
        action.()
        {:ok, state}

      used == limit + 1 ->
        {:push, {:binary, Wire.encode(Wire.rate_limited(retry_after))}, state}

      used > 2 * limit ->
        {:stop, :normal, {4006, "слишком часто"},
         [{:binary, Wire.encode(Wire.rate_limited(retry_after))}], state}

      true ->
        {:ok, state}
    end
  end

  defp frame_limits do
    gateway = Application.get_env(:kitsulan, :gateway, [])

    {Keyword.get(gateway, :client_frames, 120),
     Keyword.get(gateway, :client_frames_window_ms, 60_000)}
  end

  # Разброс новых Identify (Ш-3 разбора larperCord): после перезапуска ядра клиенты не приходят
  # за Ready разом.
  # Исход Resume — в метрики (Р339): `invalid` — сессии нет, истекла или чужая, клиенту — заново Sync.
  defp resume_event(result),
    do: :telemetry.execute([:kitsulan, :gateway, :resume], %{count: 1}, %{result: result})

  defp invalid_session(state) do
    spread =
      Application.get_env(:kitsulan, :gateway, []) |> Keyword.get(:identify_spread_ms, 5_000)

    {:push, {:binary, Wire.encode(Wire.invalid_session(false, spread))}, state}
  end

  defp close(code, reason, state), do: {:stop, :normal, {code, reason}, state}

  defp schedule_check(interval),
    do: Process.send_after(self(), :check_heartbeat, div(interval, 2))

  defp now, do: System.monotonic_time(:millisecond)
end
