defmodule KitsulanWeb.BotGateway do
  @moduledoc "Р415. JSON-шлюз ботов. Сессия не переживает отключение, пропущенные события не выдаются."
  @behaviour WebSock
  import Plug.Conn, only: [get_req_header: 2, send_resp: 3, halt: 1]
  alias Kitsulan.{BotAPI, BotEvents, Bots, Cluster, RateLimit, Repo, Secret}
  alias Kitsulan.Identity.User
  alias KitsulanWeb.BotAPI, as: JSON

  @interval 30_000
  @messages 512
  @content 32768
  @window 2048

  defstruct [
    :url,
    :actor,
    :app,
    :ip,
    :heartbeat,
    seq: 0,
    intents: 0,
    subscriptions: MapSet.new(),
    known_threads: %{},
    guilds: MapSet.new(),
    seen: :gb_sets.empty()
  ]

  def url(conn) do
    local = conn.host in ["localhost", "127.0.0.1", "::1"]

    scheme =
      if local and conn.scheme == :http and get_req_header(conn, "x-forwarded-proto") != ["https"],
        do: "ws",
        else: "wss"

    host = if String.contains?(conn.host, ":"), do: "[#{conn.host}]", else: conn.host
    port = if conn.port in [80, 443], do: "", else: ":#{conn.port}"
    ["api", version | _] = conn.path_info
    "#{scheme}://#{host}#{port}/api/#{version}/gateway/ws"
  end

  def upgrade(conn) do
    query = URI.decode_query(conn.query_string)

    cond do
      not Cluster.role?(:gateway) ->
        send_resp(conn, 503, "")

      query["encoding"] not in [nil, "json"] or query["v"] not in [nil, "10", "1"] ->
        send_resp(conn, 400, "")

      RateLimit.allow({:bot_ws, conn.remote_ip}, 60, 60_000, 12) != :ok ->
        send_resp(conn, 429, "")

      true ->
        WebSockAdapter.upgrade(
          conn,
          __MODULE__,
          %{url: url(conn), ip: conn.remote_ip},
          timeout: 90_000,
          max_frame_size: 16384
        )
    end
    |> halt()
  rescue
    _ in [WebSockAdapter.UpgradeError, ArgumentError] ->
      conn |> send_resp(400, "") |> halt()
  end

  @impl true
  def init(opts) do
    Process.send_after(self(), :identify_timeout, 10_000)
    Process.send_after(self(), :check, @interval)

    push(%__MODULE__{url: opts.url, ip: opts.ip, heartbeat: now()}, 10, %{
      heartbeat_interval: @interval
    })
  end

  @impl true
  def handle_in({data, opcode: :text}, state) do
    case Jason.decode(data) do
      {:ok, %{"op" => op} = packet} when is_integer(op) ->
        case RateLimit.allow({:bot_frames, state.ip}, 600, 60_000, 100) do
          :ok -> receive_op(op, packet["d"], state)
          _ -> close(state, 4008)
        end

      _ ->
        close(state, 4002)
    end
  end

  def handle_in(_, state), do: close(state, 4002)

  defp receive_op(1, _, state), do: push(%{state | heartbeat: now()}, 11, nil)
  defp receive_op(6, _, %{actor: nil} = state), do: push(state, 9, false)

  defp receive_op(
         2,
         %{"token" => "klb_" <> raw = token, "intents" => intents} = d,
         %{actor: nil} = state
       )
       when byte_size(raw) == 43 and is_integer(intents) and intents >= 0 do
    digest = Secret.hash(token)

    cond do
      d["shard"] not in [nil, [0, 1]] ->
        close(state, 4010)

      true ->
        case Bots.active(digest) do
          nil ->
            close(state, 4004)

          app ->
            BotEvents.subscribe(app.application_id)

            enter(%{
              state
              | actor: {app.bot_id, digest},
                app: app.application_id,
                intents: intents
            })
        end
    end
  end

  defp receive_op(2, _, %{actor: nil} = state), do: close(state, 4004)
  defp receive_op(2, _, state), do: close(state, 4005)
  defp receive_op(_, _, %{actor: nil} = state), do: close(state, 4003)
  defp receive_op(3, _, state), do: {:ok, state}
  defp receive_op(_, _, state), do: close(state, 4001)

  defp enter(state) do
    {uid, _} = state.actor
    user = JSON.user(Repo.get!(User, uid))
    {state, guilds} = sync(state)

    ready = %{
      v: 10,
      user: user,
      application: %{id: to_string(state.app), flags: 0},
      session_id: Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false),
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
  def handle_info(:identify_timeout, %{actor: nil} = state), do: close(state, 4003)

  def handle_info(:check, state) do
    cond do
      now() - state.heartbeat > 2 * @interval ->
        close(state, 4009)

      not active?(state) ->
        close(state, 4004)

      true ->
        Process.send_after(self(), :check, @interval)
        {:ok, state}
    end
  end

  def handle_info(:bot_refresh, state) do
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
      close(state, 4004)
    end
  end

  def handle_info({:bot_threads_changed, gid}, state) do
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
          {:ok, state}
      end
    else
      {:ok, state}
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
          {:ok, state}
      end
    else
      {:ok, state}
    end
  end

  def handle_info({:bot_event, gid, cid, op, value}, state) do
    if MapSet.member?(state.subscriptions, gid) and BotAPI.live?(state.actor, gid, cid) do
      deliver(state, gid, cid, op, value)
    else
      {:ok, state}
    end
  end

  def handle_info(_, state), do: {:ok, state}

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

  defp deliver(state, gid, cid, :deleted, ids) do
    keys = for id <- ids, :gb_sets.is_member({id, cid}, state.seen), do: {id, cid}
    seen = Enum.reduce(keys, state.seen, &:gb_sets.delete_any/2)

    events =
      for {id, _} <- keys,
          do:
            {"MESSAGE_DELETE",
             %{guild_id: to_string(gid), channel_id: to_string(cid), id: to_string(id)}}

    dispatch(%{state | seen: seen}, events)
  end

  defp deliver(state, gid, cid, op, message) do
    key = {message.id, cid}

    if op == :message_created or :gb_sets.is_member(key, state.seen) do
      seen = :gb_sets.add(key, state.seen)

      seen =
        if :gb_sets.size(seen) > @window, do: elem(:gb_sets.take_smallest(seen), 1), else: seen

      [row] = JSON.messages([message])
      row = Map.put(row, :guild_id, to_string(gid))
      row = if intent?(state, @content), do: row, else: %{row | content: ""}
      type = if op == :message_created, do: "MESSAGE_CREATE", else: "MESSAGE_UPDATE"
      dispatch(%{state | seen: seen}, [{type, row}])
    else
      {:ok, state}
    end
  end

  defp intent?(state, mask), do: Bitwise.band(state.intents, mask) != 0
  defp dispatch(state, []), do: {:ok, state}

  defp dispatch(state, events) do
    {frames, seq} =
      Enum.map_reduce(events, state.seq, fn {name, data}, n ->
        {{:text, Jason.encode!(%{op: 0, t: name, d: data, s: n + 1})}, n + 1}
      end)

    {:push, frames, %{state | seq: seq}}
  end

  defp push(state, op, data), do: {:push, {:text, Jason.encode!(%{op: op, d: data})}, state}
  defp close(state, code), do: {:stop, :normal, {code, ""}, state}
  defp now, do: System.monotonic_time(:millisecond)

  @impl true
  def terminate(_, _), do: :ok
end
