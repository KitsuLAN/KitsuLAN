defmodule Kitsulan.Repo.Migrations.BotUploadParts do
  use Ecto.Migration

  def up do
    alter table(:bot_uploads) do
      add :part_size, :integer
      add :assembling_at, :timestamptz
    end

    create table(:bot_upload_parts, primary_key: false) do
      add :ticket,
          references(:bot_uploads, column: :ticket, type: :binary, on_delete: :delete_all),
          primary_key: true

      add :number, :integer, primary_key: true
      add :put_key, :binary, null: false
      add :size, :integer, null: false
      add :blob, :binary
      add :checksum, :binary
    end

    create unique_index(:bot_upload_parts, [:put_key])
    execute "SELECT grant_app_role()"
  end

  def down do
    drop table(:bot_upload_parts)

    alter table(:bot_uploads) do
      remove :assembling_at
      remove :part_size
    end
  end
end
