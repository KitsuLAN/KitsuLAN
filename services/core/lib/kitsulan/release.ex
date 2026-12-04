defmodule Kitsulan.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :kitsulan

  @doc """
  Миграции — ролью владельца базы (Р314): адрес `MIGRATION_DATABASE_URL`, без него — `DATABASE_URL`
  (база одной ролью). После миграций — права рабочей роли (`grant_app_role/1`): роль, созданная позже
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
          grant_app_role(repo)
        end)
    end
  end

  @doc """
  Права рабочей роли (функция базы `grant_app_role()`) — под блокировкой, которую Ecto берёт на каждую
  миграцию (`LOCK TABLE schema_migrations`, стратегия `:table_lock` по умолчанию). Копии ядра, запущенные
  разом, проходят миграции по очереди, но после них выдавали права одновременно: GRANT переписывает строки
  каталога, не блокируя объект, и вторая транзакция падала «tuple concurrently updated». Под блокировкой
  выдачи идут по очереди и не пересекаются с миграцией другой копии, даже другой версии. Ждём сколько
  нужно, как Ecto: миграция другой копии бывает долгой. С `migration_lock: :pg_advisory_lock` выдачи
  по-прежнему шли бы по очереди, но уже не исключали бы миграции.

  Возвращает имя рабочей роли или `nil`, если её нет (база одной ролью).
  """
  def grant_app_role(repo) do
    source = repo.config()[:migration_source] || "schema_migrations"
    lock = ~s|LOCK TABLE "#{source}" IN SHARE UPDATE EXCLUSIVE MODE|

    {:ok, app} =
      repo.transaction(fn ->
        repo.query!(lock, [], timeout: :infinity)
        %{rows: [[app]]} = repo.query!("SELECT grant_app_role()")
        app
      end)

    app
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
