defmodule KitsulanWeb.HealthController do
  @moduledoc """
  `GET /health` — жив ли инстанс и какая это сборка. Служебная точка для
  Compose и администратора, вне контракта клиента.

  200 — ядро отвечает и база доступна; 503 — база недоступна.
  """

  use KitsulanWeb, :controller

  def show(conn, _params) do
    database = if database_available?(), do: "ok", else: "unavailable"
    status = if database == "ok", do: :ok, else: :service_unavailable

    conn
    |> put_status(status)
    |> json(
      Map.merge(Kitsulan.BuildInfo.info(), %{
        status: if(status == :ok, do: "ok", else: "degraded"),
        database: database
      })
    )
  end

  defp database_available? do
    match?({:ok, _}, Ecto.Adapters.SQL.query(Kitsulan.Repo, "SELECT 1", [], timeout: 1_000))
  rescue
    DBConnection.ConnectionError -> false
  end
end
