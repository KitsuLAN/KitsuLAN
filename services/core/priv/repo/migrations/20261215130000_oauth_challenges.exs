defmodule Kitsulan.Repo.Migrations.OAuthChallenges do
  use Ecto.Migration

  def change do
    create table(:oauth_challenges, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :token, :text, null: false
      add :expires_at, :utc_datetime_usec, null: false
    end
  end
end
