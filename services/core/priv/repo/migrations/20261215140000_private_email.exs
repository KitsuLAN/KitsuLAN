defmodule Kitsulan.Repo.Migrations.PrivateEmail do
  use Ecto.Migration

  def change do
    create table(:private_emails, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :lookup, :binary, null: false
      add :sealed, :binary, null: false
      add :recovery, :boolean, null: false, default: false
      add :check_ip, :boolean, null: false, default: false
      add :ip_mac, :binary
      add :ip_until, :utc_datetime_usec
    end

    create unique_index(:private_emails, [:lookup])
    create index(:private_emails, [:ip_until])

    create table(:email_challenges, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :purpose, :text, primary_key: true
      add :proof, :binary, null: false
      add :expires_at, :utc_datetime_usec, null: false
    end

    create index(:email_challenges, [:expires_at])
  end
end
