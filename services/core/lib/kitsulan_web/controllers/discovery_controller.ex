defmodule KitsulanWeb.DiscoveryController do
  @moduledoc "Публичное обнаружение инстанса. По умолчанию клиент остаётся на исходном адресе."
  use KitsulanWeb, :controller

  def show(conn, _) do
    conn
    |> put_resp_header("cache-control", "public, max-age=300")
    |> json(%{version: 1, base_url: Application.get_env(:kitsulan, :discovery_url, "/")})
  end
end
