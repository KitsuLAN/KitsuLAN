defmodule Kitsulan.Repo.Migrations.DirectoryPeers do
  use Ecto.Migration

  def change do
    alter table(:guild_directory) do
      add :share_with_partners, :boolean, null: false, default: false
    end

    create table(:directory_peers, primary_key: false) do
      add :origin, :text, primary_key: true
      add :public_key, :binary, null: false
      add :version, :bigint, null: false
      add :synced_at, :bigint, null: false, default: 0
      add :last_request, :bigint, null: false, default: 0
    end

    create unique_index(:directory_peers, [:public_key])

    create table(:directory_imports, primary_key: false) do
      add :id, :bigserial, primary_key: true

      add :origin,
          references(:directory_peers, column: :origin, type: :text, on_delete: :delete_all),
          null: false

      add :guild_id, :bigint, null: false
      add :category, :string, null: false
      add :language, :string, null: false
      add :search_text, :text, null: false
      add :listing, :binary, null: false
    end

    create unique_index(:directory_imports, [:origin, :guild_id])
  end
end
