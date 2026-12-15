defmodule Kitsulan.Repo.Migrations.SsoLogin do
  use Ecto.Migration

  def change do
    alter table(:profile_connections) do
      add :provider_key, :binary
      add :can_login, :boolean, null: false, default: false
    end

    create table(:sso_logins, primary_key: false) do
      add :secret_hash, :binary, primary_key: true

      add :connection_id, references(:profile_connections, type: :bigint, on_delete: :delete_all),
        null: false

      add :code_hash, :binary
      add :expires_at, :utc_datetime_usec, null: false
    end

    create index(:sso_logins, [:connection_id])
    create index(:sso_logins, [:expires_at])
  end
end
