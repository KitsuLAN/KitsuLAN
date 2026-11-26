defmodule KitsulanWeb.Cors do
  @moduledoc """
  Запросы с любого адреса (Р60): веб-клиент на другом адресе и оболочка Tauri
  (`tauri://`) зовут команды `/rpc` из браузерного окружения.

  Безопасно, потому что сессия — токен в заголовке `Authorization`, а не
  cookie: чужая страница не может отправить запрос от имени пользователя, не
  зная токена (CSRF невозможен). Шлюз (`/gateway`) — WebSocket, его браузер
  не ограничивает, и `Origin` ядро не проверяет.

  Предварительный запрос (`OPTIONS` с `Access-Control-Request-Method`)
  отвечается сразу, остальным ответам добавляется
  `Access-Control-Allow-Origin: *`.
  """

  @behaviour Plug

  import Plug.Conn

  # Сутки: браузер не повторяет предварительный запрос перед каждой командой.
  @max_age "86400"

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: "OPTIONS"} = conn, _opts) do
    case get_req_header(conn, "access-control-request-method") do
      [] ->
        allow_origin(conn)

      _ ->
        conn
        |> put_resp_header("access-control-allow-origin", "*")
        |> put_resp_header("access-control-allow-methods", "GET, POST, OPTIONS")
        |> put_resp_header("access-control-allow-headers", requested_headers(conn))
        |> put_resp_header("access-control-max-age", @max_age)
        |> send_resp(204, "")
        |> halt()
    end
  end

  def call(conn, _opts), do: allow_origin(conn)

  defp allow_origin(conn), do: put_resp_header(conn, "access-control-allow-origin", "*")

  # Заголовки, которые клиент собирается прислать (Connect, Idempotency-Key, Authorization).
  defp requested_headers(conn) do
    case get_req_header(conn, "access-control-request-headers") do
      [headers | _] ->
        headers

      [] ->
        "authorization, content-type, connect-protocol-version, connect-timeout-ms, idempotency-key"
    end
  end
end
