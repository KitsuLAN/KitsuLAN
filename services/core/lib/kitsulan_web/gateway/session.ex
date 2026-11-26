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
  """

  use GenServer, restart: :temporary

  require Logger

  alias Kitsulan.Guilds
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
    seq: 0,
    buffer: :queue.new(),
    buffer_count: 0,
    buffer_bytes: 0,
    # guild_id => ref наблюдения за процессом гильдии
    guilds: %{}
  ]

  # --- Входы для соединения ---

  @doc "Новая сессия для `Identify`: подписки и кадр `Ready`."
  @spec start(Kitsulan.Identity.User.t(), Kitsulan.Identity.Device.t(), pid()) ::
          {:ok, pid(), binary()} | {:error, term()}
  def start(user, device, connection) do
    id = :crypto.strong_rand_bytes(16)
    args = %{id: id, user: user, device_id: device.id, connection: connection}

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
       connection_ref: Process.monitor(args.connection)
     }}
  end

  @impl true
  def handle_call(:ready, _from, state) do
    {snapshots, state} =
      Enum.flat_map_reduce(Guilds.member_guild_ids(state.user.id), state, fn guild_id, state ->
        case subscribe(state, guild_id) do
          {:ok, snapshot, state} -> {[snapshot], state}
          {:error, state} -> {[], state}
        end
      end)

    read_states = Enum.flat_map(snapshots, &read_states(&1, state.user.id))

    frame =
      Wire.ready(state.id, state.user, Enum.map(snapshots, &Wire.guild_snapshot/1), read_states)

    {:reply, Wire.encode(frame), state}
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

      {:reply, {:ok, frames},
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

  @impl true
  def handle_info({:guild_event, guild_id, {:guild_deleted, _} = event}, state) do
    state = forget_guild(state, guild_id)
    emit(state, Wire.guild_event(event, guild_id, state.user.id))
  end

  def handle_info({:guild_event, guild_id, event}, state) do
    case Wire.guild_event(event, guild_id, state.user.id) do
      nil -> {:noreply, state}
      kind -> emit(state, kind)
    end
  end

  def handle_info({:guild_snapshot, _guild_id, snapshot}, state) do
    emit(state, Wire.guild_created(Wire.guild_snapshot(snapshot)))
  end

  def handle_info({:guild_removed, guild_id}, state) do
    emit(forget_guild(state, guild_id), Wire.guild_gone(guild_id, false))
  end

  def handle_info({:joined_guild, guild_id}, state) do
    if Map.has_key?(state.guilds, guild_id) do
      {:noreply, state}
    else
      case subscribe(state, guild_id) do
        {:ok, snapshot, state} -> emit(state, Wire.guild_created(Wire.guild_snapshot(snapshot)))
        {:error, state} -> {:noreply, state}
      end
    end
  end

  def handle_info({:read_state_changed, guild_id, channel_id}, state) do
    case Messages.read_state(guild_id, state.user.id, channel_id) do
      {:ok, view} -> emit(state, Wire.read_state_updated(view))
      {:error, _} -> {:noreply, state}
    end
  end

  def handle_info(:device_revoked, state) do
    close(state, 4009, "устройство отозвано")
    {:stop, :normal, state}
  end

  # Соединение ушло — ждём Resume в пределах окна.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{connection_ref: ref} = state) do
    timer = Process.send_after(self(), :resume_expired, setting(:resume_window_ms))
    {:noreply, %{state | connection: nil, connection_ref: nil, detach_timer: timer}}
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
      {:ok, snapshot, state} -> emit(state, Wire.guild_created(Wire.guild_snapshot(snapshot)))
      {:error, state} -> emit(state, Wire.guild_gone(guild_id, false))
    end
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
    case Map.pop(state.guilds, guild_id) do
      {nil, _} ->
        state

      {ref, guilds} ->
        Process.demonitor(ref, [:flush])
        %{state | guilds: guilds}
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
