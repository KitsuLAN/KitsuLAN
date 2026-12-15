defmodule Kitsulan.Repo.Migrations.UnifiedPushChallenges do
  use Ecto.Migration

  def change do
    create table(:unified_push_challenges, primary_key: false) do
      add :device_id, references(:devices, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :digest, :binary, null: false
      add :expires, :utc_datetime_usec, null: false
    end

    create index(:unified_push_challenges, [:expires])
  end
end
