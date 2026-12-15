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
    {%{state | guilds: MapSet.new(Map.keys(guilds)), subscriptions: allowed}, guilds}
  end

  defp creates(guilds) do
    for {gid, g} <- guilds do
      id = to_string(gid)

      role = %{
        id: id,
        name: "@everyone",
        permissions: "1024",
        position: 0,
        color: 0,
        hoist: false,
        managed: false,
        mentionable: false
      }

      {"GUILD_CREATE",
       %{
         id: id,
         name: g.name,
         icon: nil,
         owner_id: "0",
         unavailable: false,
         channels: Enum.map(g.channels, &JSON.channel/1),
         roles: [role],
         members: [],
         member_count: 0,
         features: [],
         threads: [],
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
      dispatch(%{next | seen: :gb_sets.empty()}, removed ++ creates(added))
    else
      close(state, 4004)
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
