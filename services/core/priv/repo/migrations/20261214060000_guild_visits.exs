defmodule Kitsulan.Repo.Migrations.GuildVisits do
  use Ecto.Migration

  def change do
    alter table(:guilds) do
      add :visits_enabled, :boolean, default: false, null: false
    end

    alter table(:guild_invites) do
      add :allow_visit, :boolean, default: false, null: false
    end

    create table(:guild_visits, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), null: false

      add :code, references(:guild_invites, column: :code, type: :string, on_delete: :delete_all),
        null: false

      add :started_at, :utc_datetime_usec, null: false
    end

    create index(:guild_visits, [:guild_id])
    create index(:guild_visits, [:code])
  end
end
