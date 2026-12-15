defmodule Kitsulan.Repo.Migrations.PasskeySecondFactor do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :passkey_mfa, :boolean, null: false, default: false
    end

    alter table(:passkey_challenges) do
      add :login_binding, :binary
    end

    create table(:mfa_backup_codes, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :digest, :binary, primary_key: true
    end
  end
end
