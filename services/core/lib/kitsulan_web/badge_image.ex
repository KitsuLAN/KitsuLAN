defmodule KitsulanWeb.BadgeImage do
  @moduledoc "Публичная картинка значка по SHA-256. Сведения о выдаче здесь недоступны."
  import Plug.Conn
  def init(opts), do: opts

  def call(%{path_params: %{"key" => key}} = conn, _) do
    with true <- byte_size(key) == 64,
         {mime, image} <- Kitsulan.InstanceBadges.image(key) do
      conn
      |> put_resp_header("content-type", mime)
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "public, max-age=86400, immutable")
      |> send_resp(200, image)
    else
      _ -> send_resp(conn, 404, "")
    end
  end
end
