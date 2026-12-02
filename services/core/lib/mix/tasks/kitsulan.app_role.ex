defmodule Mix.Tasks.Kitsulan.AppRole do
  @shortdoc "Рабочая роль базы для разработки и тестов (Р314)"
  @moduledoc """
  Создаёт рабочую роль ядра `<пользователь Repo>_app` (пароль — то же имя), если её нет, — в базе
  разработки и тестов, где пользователь `Kitsulan.Repo` может создавать роли. В бою роль создаёт
  запускатель образа Postgres (`deploy/postgres/launcher`) с паролем из `KITSULAN_DB_APP_PASSWORD`;
  права ей выдаёт миграция (`grant_app_role()`).

      mix kitsulan.app_role
  """
  use Mix.Task

  @impl true
  def run(_args) do
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:postgrex)

    config = Application.fetch_env!(:kitsulan, Kitsulan.Repo)
    app = Keyword.fetch!(config, :username) <> "_app"

    {:ok, conn} =
      config
      |> Keyword.take([:hostname, :port, :username, :password])
      |> Keyword.put(:database, "postgres")
      |> Postgrex.start_link()

    %{rows: [[exists]]} =
      Postgrex.query!(conn, "SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = $1)", [app])

    unless exists do
      quoted = ~s("#{String.replace(app, ~s("), ~s(""))}")
      literal = "'#{String.replace(app, "'", "''")}'"
      Postgrex.query!(conn, "CREATE ROLE #{quoted} LOGIN PASSWORD #{literal}", [])
      Mix.shell().info("Рабочая роль #{app} создана.")
    end

    GenServer.stop(conn)
  end
end
