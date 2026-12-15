defmodule Kitsulan.Repo.Migrations.OauthProvider do
  use Ecto.Migration

  def change do
    create table(:oauth_clients, primary_key: false) do
      add :application_id,
          references(:developer_applications, type: :bigint, on_delete: :delete_all),
          primary_key: true

      add :redirect_uri, :text, null: false
      add :secret_hash, :binary
      add :version, :bigint, null: false
    end

    create table(:oauth_grants, primary_key: false) do
      add :id, :bigint, primary_key: true

      add :application_id,
          references(:oauth_clients,
            column: :application_id,
            type: :bigint,
            on_delete: :delete_all
          ), null: false

      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :scope, :text, null: false
      add :expires_at, :bigint, null: false
      add :challenge, :text, null: false
      add :code_hash, :binary, null: false
      add :access_hash, :binary
      add :access_until, :bigint
      add :refresh_hash, :binary
    end

    create unique_index(:oauth_grants, [:code_hash])
    create unique_index(:oauth_grants, [:access_hash])
    create unique_index(:oauth_grants, [:refresh_hash])
    create index(:oauth_grants, [:user_id, :application_id])
    create index(:oauth_grants, [:application_id])
    create index(:oauth_grants, [:expires_at])

    create table(:oauth_used_refresh, primary_key: false) do
      add :digest, :binary, primary_key: true
      add :grant_id, references(:oauth_grants, type: :bigint, on_delete: :delete_all), null: false
    end

    create index(:oauth_used_refresh, [:grant_id])
  end
end
