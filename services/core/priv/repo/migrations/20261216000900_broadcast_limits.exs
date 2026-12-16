defmodule Kitsulan.Repo.Migrations.BroadcastLimits do
  use Ecto.Migration

  def change do
    alter table(:instance_settings) do
      add :max_broadcasts, :integer, null: false, default: 0
      add :max_broadcast_viewers, :integer, null: false, default: 0
    end
  end
end
