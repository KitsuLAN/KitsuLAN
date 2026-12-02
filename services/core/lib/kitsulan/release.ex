defmodule Kitsulan.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :kitsulan

  @doc """
  Миграции — ролью владельца базы (Р314): адрес `MIGRATION_DATABASE_URL`, без него — `DATABASE_URL`
  (база одной ролью). После миграций — права рабочей роли (`grant_app_role()`): роль, созданная позже
  базы, их получит.
  """
  def migrate do
    load_app()
    owner_url = System.get_env("MIGRATION_DATABASE_URL")

    for repo <- repos() do
      if owner_url do
        Application.put_env(
          @app,
          repo,
          Keyword.put(Application.get_env(@app, repo, []), :url, owner_url)
        )
      end

      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn repo ->
          Ecto.Migrator.run(repo, :up, all: true)
          repo.query!("SELECT grant_app_role()")
        end)
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
