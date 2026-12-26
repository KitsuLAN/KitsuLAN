defmodule KitsulanWeb.BotGateway do
  @moduledoc "Р415. JSON-шлюз ботов. Подписки и повтор событий принадлежат сессии."
  @behaviour WebSock
  import Plug.Conn, only: [get_req_header: 2, send_resp: 3, halt: 1]
  alias Kitsulan.{Bots, Cluster, RateLimit, Secret}
  alias KitsulanWeb.BotGatewaySession, as: Session

  @interval 30_000
  defstruct [:url, :actor, :ip, :heartbeat, :session]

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

  defp receive_op(
         6,
         %{"token" => "klb_" <> raw = token, "session_id" => sid, "seq" => seq},
         %{actor: nil} = state
       )
       when byte_size(raw) == 43 and is_binary(sid) and byte_size(sid) == 22 and is_integer(seq) and
              seq > 0 do
    digest = Secret.hash(token)

    case Session.resume(sid, digest, seq) do
      {:ok, pid} -> attach(state, pid, digest)
      :timeout -> close(state, 4009)
      _ -> push(state, 9, false)
    end
  end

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
            case Session.start(app, digest, intents, state.url) do
              {:ok, pid} -> attach(state, pid, digest)
              _ -> close(state, 4009)
            end
        end
    end
  end

  defp receive_op(2, _, %{actor: nil} = state), do: close(state, 4004)
  defp receive_op(2, _, state), do: close(state, 4005)
  defp receive_op(_, _, %{actor: nil} = state), do: close(state, 4003)
  defp receive_op(3, _, state), do: {:ok, state}
  defp receive_op(_, _, state), do: close(state, 4001)

  defp attach(state, pid, digest) do
    Process.monitor(pid)
    {:ok, %{state | session: pid, actor: digest}}
  end

  @impl true
  def handle_info(:identify_timeout, %{actor: nil} = state), do: close(state, 4003)

  def handle_info(:check, state) do
    cond do
      now() - state.heartbeat > 2 * @interval ->
        close(state, 4009)

      is_nil(Bots.active(state.actor)) ->
        close(state, 4004)

      true ->
        Process.send_after(self(), :check, @interval)
        {:ok, state}
    end
  end

  def handle_info({:dispatch, pid, frames}, %{session: pid} = state), do: {:push, frames, state}

  def handle_info({:DOWN, _, :process, pid, reason}, %{session: pid} = state),
    do: close(state, if(reason == {:shutdown, :revoked}, do: 4004, else: 4009))

  def handle_info(_, state), do: {:ok, state}

  defp push(state, op, data), do: {:push, {:text, Jason.encode!(%{op: op, d: data})}, state}
  defp close(state, code), do: {:stop, :normal, {code, ""}, state}
  defp now, do: System.monotonic_time(:millisecond)

  @impl true
  def terminate(_, %{session: nil}), do: :ok
  def terminate(_, state), do: GenServer.cast(state.session, {:detach, self()})
end
