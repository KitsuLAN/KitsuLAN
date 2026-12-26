defmodule Kitsulan.Repo.Migrations.BotUploads do
  use Ecto.Migration

  def up do
    create table(:bot_uploads, primary_key: false) do
      add :ticket, :binary, primary_key: true
      add :put_key, :binary, null: false
      add :role_id, references(:roles, type: :bigint, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      add :channel_id, :bigint, null: false
      add :filename, :text, null: false
      add :size, :bigint, null: false
      add :expires_at, :timestamptz, null: false
      add :blob, :binary
      add :used, :boolean, null: false, default: false
    end

    create unique_index(:bot_uploads, [:put_key])
    create index(:bot_uploads, [:role_id])
    create index(:bot_uploads, [:expires_at])
    execute "SELECT grant_app_role()"
  end

  def down do
    drop table(:bot_uploads)
  end
end
