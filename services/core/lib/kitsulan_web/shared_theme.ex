defmodule KitsulanWeb.SharedTheme do
  @moduledoc "Публичная выдача CSS. До Plug.Head, чтобы карточки не читали текст темы."
  import Plug.Conn
  def init(opts), do: opts

  def call(%{path_info: ["themes", key], method: method} = conn, _)
      when method in ["HEAD", "GET"] do
    conn =
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")

    with <<code::binary-size(32), ".css">> <- key,
         css when is_binary(css) <- Kitsulan.SharedThemes.fetch(code, method) do
      conn |> put_resp_content_type("text/css") |> send_resp(200, css) |> halt()
    else
      _ -> conn |> send_resp(404, "") |> halt()
    end
  end

  def call(conn, _), do: conn
end
