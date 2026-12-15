defmodule Kitsulan.Repo.Migrations.ProfileConnections do
  use Ecto.Migration

  def change do
    create table(:domain_challenges, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :domain, :text, null: false
      add :token, :text, null: false
      add :initiation_token, :text, null: false
      add :expires_at, :utc_datetime_usec, null: false
    end

    create table(:profile_connections, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :provider, :text, null: false
      add :subject, :text, null: false
      add :name, :text, null: false
      add :url, :text, null: false
      add :visibility_flags, :integer, null: false, default: 0
      add :sort_order, :integer, null: false
    end

    create unique_index(:profile_connections, [:provider, :subject])
    create index(:profile_connections, [:user_id, :sort_order])

    create constraint(:profile_connections, :valid_connection_visibility,
             check: "visibility_flags BETWEEN 0 AND 7"
           )
  end
end
