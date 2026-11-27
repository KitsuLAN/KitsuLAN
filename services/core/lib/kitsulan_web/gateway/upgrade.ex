defmodule KitsulanWeb.Gateway.Upgrade do
  @moduledoc "`GET /gateway` — переход на WebSocket шлюза (`KitsulanWeb.Gateway.Connection`)."

  @behaviour Plug

  import Plug.Conn

  @max_frame_bytes 1024 * 1024

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn
    |> WebSockAdapter.upgrade(
      KitsulanWeb.Gateway.Connection,
      # Откуда пришли — для правил частоты команд в мутациях (Ш5.3г).
      %{remote_ip: conn.remote_ip |> :inet.ntoa() |> to_string()},
      timeout: 120_000,
      max_frame_size: @max_frame_bytes
    )
    |> halt()
  rescue
    WebSockAdapter.UpgradeError ->
      conn |> send_resp(400, "ожидается WebSocket") |> halt()
  end
end
