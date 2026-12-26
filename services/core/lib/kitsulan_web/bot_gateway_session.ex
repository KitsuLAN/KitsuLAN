defmodule KitsulanWeb.BotGatewaySession do
  @moduledoc """
  Сессия бота продолжает принимать события во время разрыва WebSocket.
  Один процесс упорядочивает повтор и новые события для всех узлов кластера.
  """
  use GenServer, restart: :temporary
  alias Kitsulan.{BotAPI, BotEvents, Bots, Repo}
  alias Kitsulan.Identity.User
  alias KitsulanWeb.BotAPI, as: JSON

  @messages 512
  @direct 4096
  @content 32768
  @window 2048

  defstruct [
    :url,
    :actor,
    :app,
    :sid,
    :socket,
    :monitor,
    :expiry,
    :deadline,
    queue: :queue.new(),
    bytes: 0,
    floor: 0,
    seq: 0,
    intents: 0,
    subscriptions: MapSet.new(),
    known_threads: %{},
    guilds: MapSet.new(),
    seen: :gb_sets.empty()
  ]

  def start(app, digest, intents, url) do
    DynamicSupervisor.start_child(
      KitsulanWeb.Gateway.Supervisor,
      {__MODULE__, {self(), app, digest, intents, url}}
    )
  end

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  def resume(sid, digest, seq) do
    case :pg.get_members(BotEvents, {:session, sid}) do
      [pid] -> GenServer.call(pid, {:resume, digest, seq}, 10_000)
      _ -> :invalid
    end
  catch
    :exit, {:timeout, _} -> :timeout
    :exit, _ -> :invalid
  end

  @impl true
  def init({socket, app, digest, intents, url}) do
    sid = Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    :pg.join(BotEvents, {:session, sid}, self())
    BotEvents.subscribe(app.application_id)
    if Bitwise.band(intents, @direct) != 0, do: BotEvents.watch_direct(app.bot_id)

    state = %__MODULE__{
      actor: {app.bot_id, digest},
      app: app.application_id,
      intents: intents,
      url: url,
      sid: sid,
      socket: socket,
      monitor: Process.monitor(socket)
    }

    {:ok, state, {:continue, :enter}}
  end

  @impl true
  def handle_continue(:enter, state), do: enter(state)

  @impl true
  def handle_call({:resume, digest, seq}, {socket, _}, %{socket: nil, actor: {_, digest}} = state) do
    if now() < state.deadline and seq >= state.floor and seq <= state.seq and active?(state) do
      pending = for {n, frame, scope} <- :queue.to_list(state.queue), n > seq, do: {frame, scope}

      if permitted?(state, pending) do
        Process.cancel_timer(state.expiry)

        state = %{
          state
          | socket: socket,
            monitor: Process.monitor(socket),
            expiry: nil,
            deadline: nil
        }

        if pending != [], do: send(socket, {:dispatch, self(), Enum.map(pending, &elem(&1, 0))})
        {:noreply, next} = dispatch(state, [{"RESUMED", %{_trace: []}}])
        {:reply, {:ok, self()}, next}
      else
        {:stop, :normal, :invalid, state}
      end
    else
      {:reply, :invalid, state}
    end
  end

  def handle_call(_, _, state), do: {:reply, :invalid, state}

  defp permitted?(state, pending) do
    pending
    |> Enum.map(&elem(&1, 1))
    |> Enum.uniq()
    |> Enum.all?(fn
      nil ->
        true

      {:direct, cid} ->
        Kitsulan.BotDirect.live?(state.actor, cid)

      {:message, gid, cid} ->
        BotAPI.live?(state.actor, gid, cid)

      {:thread, id} ->
        match?({:ok, %Kitsulan.Threads.Thread{}}, BotAPI.channel(state.actor, id, :show))
    end)
  end

  @impl true
  def handle_cast({:detach, socket}, %{socket: socket} = state), do: detach(state)
  def handle_cast(_, state), do: {:noreply, state}

  defp detach(state) do
    Process.demonitor(state.monitor, [:flush])
    window = setting(:resume_window_ms, 120_000)
    timer = :erlang.start_timer(window, self(), :expire)
    {:noreply, %{state | socket: nil, monitor: nil, expiry: timer, deadline: now() + window}}
  end

  defp enter(state) do
    {uid, _} = state.actor
    user = JSON.user(Repo.get!(User, uid))
    {state, guilds} = sync(state)

    ready = %{
      v: 10,
      user: user,
      application: %{id: to_string(state.app), flags: 0},
      session_id: state.sid,
      resume_gateway_url: state.url,
      guilds: Enum.map(guilds, fn {id, _} -> %{id: to_string(id), unavailable: true} end)
    }

    dispatch(state, [{"READY", ready} | creates(guilds)])
  end

  defp sync(state) do
    guilds = BotEvents.snapshots(state.actor)

    allowed =
      for {id, g} <- guilds, g.live and intent?(state, @messages), into: MapSet.new(), do: id

    BotEvents.update(state.subscriptions, allowed)
    ids = MapSet.new(Map.keys(guilds))

    guilds =
      if intent?(state, 1) do
        BotEvents.watch_threads(state.guilds, ids)
        guilds
      else
        Map.new(guilds, fn {gid, g} -> {gid, %{g | threads: []}} end)
      end

    known = for {gid, g} <- guilds, t <- g.threads, into: %{}, do: {{gid, t.id}, thread_ref(t)}
    {%{state | guilds: ids, subscriptions: allowed, known_threads: known}, guilds}
  end

  # В API Discord номера битов отличаются от внутренних прав KitsuLAN.
  defp role_permissions(mask) do
    for {key, bit} <- [
          view_channel: 10,
          send_messages: 11,
          read_history: 16,
          attach_files: 15,
          send_messages_in_threads: 38
        ],
        Kitsulan.Guilds.Permissions.has?(mask, key),
        reduce: 0 do
      acc -> Bitwise.bor(acc, Bitwise.bsl(1, bit))
    end
    |> to_string()
  end

  defp creates(guilds) do
    for {gid, g} <- guilds do
      id = to_string(gid)

      role = %{
        id: id,
        name: "@everyone",
        permissions: if(g.role, do: role_permissions(g.everyone), else: "1024"),
        position: 0,
        color: 0,
        hoist: false,
        managed: false,
        mentionable: false
      }

      roles =
        if bot = g.role do
          [
            role,
            Map.put(
              %{
                role
                | id: to_string(bot.id),
                  name: bot.name,
                  managed: true,
                  permissions: role_permissions(bot.permissions),
                  position: bot.position
              },
              :tags,
              %{bot_id: to_string(bot.bot_id)}
            )
          ]
        else
          [role]
        end

      {"GUILD_CREATE",
       %{
         id: id,
         name: g.name,
         icon: nil,
         owner_id: "0",
         unavailable: false,
         channels: Enum.map(g.channels, &JSON.channel/1),
         roles: roles,
         members: [],
         member_count: 0,
         features: [],
         threads: Enum.map(g.threads, &JSON.channel/1),
         emojis: [],
         stickers: [],
         presences: [],
         voice_states: [],
         large: false
       }}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, %{monitor: ref} = state), do: detach(state)

  def handle_info({:timeout, timer, :expire}, %{expiry: timer} = state),
    do: {:stop, :normal, state}

  def handle_info(:bot_refresh, %{socket: nil} = state), do: {:stop, :normal, state}

  def handle_info(:bot_refresh, state) do
    state = invalidate(state)

    if active?(state) do
      {next, guilds} = sync(state)

      removed =
        for id <- MapSet.difference(state.guilds, next.guilds),
            do: {"GUILD_DELETE", %{id: to_string(id), unavailable: false}}

      added = Map.drop(guilds, MapSet.to_list(state.guilds))
      common = Map.take(guilds, MapSet.to_list(state.guilds))
      changes = thread_changes(state.known_threads, next.known_threads, common)
      dispatch(%{next | seen: :gb_sets.empty()}, removed ++ creates(added) ++ changes)
    else
      {:stop, {:shutdown, :revoked}, state}
    end
  end

  def handle_info({:bot_threads_changed, gid}, state) do
    state = invalidate(state)

    if intent?(state, 1) and MapSet.member?(state.guilds, gid) do
      case BotAPI.threads(state.actor, gid) do
        {:ok, threads} ->
          old = Map.filter(state.known_threads, fn {{id, _}, _} -> id == gid end)
          new = Map.new(threads, &{{gid, &1.id}, thread_ref(&1)})
          known = state.known_threads |> Map.drop(Map.keys(old)) |> Map.merge(new)

          dispatch(
            %{state | known_threads: known},
            thread_changes(old, new, %{gid => %{threads: threads}})
          )

        _ ->
          {:noreply, state}
      end
    else
      {:noreply, state}
    end
  end

  def handle_info({:bot_thread, gid, id, op}, state) do
    key = {gid, id}
    old = state.known_threads[key]

    if intent?(state, 1) and MapSet.member?(state.guilds, gid) do
      case BotAPI.channel(state.actor, id, :show) do
        {:ok, %Kitsulan.Threads.Thread{guild_id: ^gid, archived: false} = thread} ->
          data = JSON.channel(thread)
          next = %{state | known_threads: Map.put(state.known_threads, key, thread_ref(thread))}

          if old,
            do: dispatch(next, [{"THREAD_UPDATE", data}]),
            else:
              dispatch(next, [
                {"THREAD_CREATE", Map.put(data, :newly_created, op == :thread_created)}
              ])

        {:ok, %Kitsulan.Threads.Thread{guild_id: ^gid, archived: true} = thread}
        when not is_nil(old) ->
          dispatch(%{state | known_threads: Map.delete(state.known_threads, key)}, [
            {"THREAD_UPDATE", JSON.channel(thread)}
          ])

        _ when not is_nil(old) ->
          dispatch(%{state | known_threads: Map.delete(state.known_threads, key)}, [
            {"THREAD_DELETE", old}
          ])

        _ ->
          {:noreply, state}
      end
    else
      {:noreply, state}
    end
  end

  def handle_info({:bot_direct, cid, op, value}, state) do
    if intent?(state, @direct) and Kitsulan.BotDirect.live?(state.actor, cid),
      do: deliver(state, nil, cid, op, value),
      else: {:noreply, state}
  end

  def handle_info({:bot_event, gid, cid, op, value}, state) do
    if MapSet.member?(state.subscriptions, gid) and BotAPI.live?(state.actor, gid, cid) do
      deliver(state, gid, cid, op, value)
    else
      {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  defp thread_changes(old, new, guilds) do
    removed =
      for {{gid, _} = key, ref} <- old,
          Map.has_key?(guilds, gid),
          not Map.has_key?(new, key),
          do: {"THREAD_DELETE", ref}

    added =
      for {gid, g} <- guilds,
          t <- g.threads,
          not Map.has_key?(old, {gid, t.id}),
          do: {"THREAD_CREATE", JSON.channel(t)}

    removed ++ added
  end

  defp thread_ref(t), do: Map.take(JSON.channel(t), [:id, :guild_id, :parent_id, :type])

  defp active?(%{actor: {_, hash}}), do: Bots.active(hash) != nil

  defp with_guild(row, nil), do: row
  defp with_guild(row, gid), do: Map.put(row, :guild_id, to_string(gid))

  defp deliver(state, gid, cid, :deleted, ids) do
    keys = for id <- ids, :gb_sets.is_member({id, cid}, state.seen), do: {id, cid}
    seen = Enum.reduce(keys, state.seen, &:gb_sets.delete_any/2)

    events =
      for {id, _} <- keys,
          do:
            {"MESSAGE_DELETE", with_guild(%{channel_id: to_string(cid), id: to_string(id)}, gid)}

    dispatch(%{state | seen: seen}, events)
  end

  defp deliver(state, gid, cid, op, message) do
    key = {message.id, cid}

    if op == :message_created or :gb_sets.is_member(key, state.seen) do
      seen = :gb_sets.add(key, state.seen)

      seen =
        if :gb_sets.size(seen) > @window, do: elem(:gb_sets.take_smallest(seen), 1), else: seen

      [row] = JSON.messages([message])
      row = with_guild(row, gid)
      row = if is_nil(gid) or intent?(state, @content), do: row, else: %{row | content: ""}
      type = if op == :message_created, do: "MESSAGE_CREATE", else: "MESSAGE_UPDATE"
      dispatch(%{state | seen: seen}, [{type, row}])
    else
      {:noreply, state}
    end
  end

  defp intent?(state, mask), do: Bitwise.band(state.intents, mask) != 0

  defp dispatch(state, []), do: {:noreply, state}

  defp dispatch(state, events) do
    {frames, next} =
      Enum.map_reduce(events, state, fn {name, data}, acc ->
        seq = acc.seq + 1
        frame = {:text, Jason.encode!(%{op: 0, t: name, d: data, s: seq})}
        {frame, remember(%{acc | seq: seq}, frame, name, data)}
      end)

    if state.socket, do: send(state.socket, {:dispatch, self(), frames})
    {:noreply, next}
  end

  # Снимки содержат сразу несколько каналов. При потере снимка требуется IDENTIFY.
  defp remember(state, _, name, _) when name in ["READY", "GUILD_CREATE"], do: invalidate(state)

  defp remember(state, {:text, bytes} = frame, name, data) do
    scope =
      case name do
        "MESSAGE_" <> _ ->
          if data[:guild_id],
            do: {:message, String.to_integer(data.guild_id), String.to_integer(data.channel_id)},
            else: {:direct, String.to_integer(data.channel_id)}

        "THREAD_DELETE" ->
          nil

        "THREAD_" <> _ ->
          {:thread, String.to_integer(data.id)}

        _ ->
          nil
      end

    queue = :queue.in({state.seq, frame, scope}, state.queue)
    trim(%{state | queue: queue, bytes: state.bytes + byte_size(bytes)})
  end

  defp trim(state) do
    if state.seq - state.floor > setting(:max_buffer_events, 2000) or
         state.bytes > setting(:max_buffer_bytes, 4_194_304) do
      {{:value, {floor, {:text, bytes}, _}}, queue} = :queue.out(state.queue)
      trim(%{state | queue: queue, floor: floor, bytes: state.bytes - byte_size(bytes)})
    else
      state
    end
  end

  defp invalidate(state), do: %{state | queue: :queue.new(), bytes: 0, floor: state.seq}

  defp setting(key, default),
    do: Keyword.get(Application.get_env(:kitsulan, :gateway, []), key, default)

  defp now, do: System.monotonic_time(:millisecond)
end
