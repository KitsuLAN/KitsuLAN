defmodule Kitsulan.Repo.Migrations.ApplicationBots do
  use Ecto.Migration

  def change do
    create table(:application_bots, primary_key: false) do
      add :application_id,
          references(:developer_applications, type: :bigint, on_delete: :delete_all),
          primary_key: true

      add :bot_id, references(:users, type: :bigint), null: false
      add :requests_send, :boolean, null: false
      add :requests_history, :boolean, null: false
      add :token_hash, :binary
    end

    create unique_index(:application_bots, [:bot_id])
    create unique_index(:application_bots, [:token_hash])

    create table(:guild_bots, primary_key: false) do
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), primary_key: true

      add :application_id,
          references(:application_bots,
            column: :application_id,
            type: :bigint,
            on_delete: :delete_all
          ),
          primary_key: true

      add :send, :boolean, null: false
      add :history, :boolean, null: false
    end

    create index(:guild_bots, [:application_id])
  end
end
