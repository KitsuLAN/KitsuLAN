defmodule Kitsulan.Repo.Migrations.MessageHistoryCutoff do
  use Ecto.Migration

  def change do
    alter table(:guilds) do
      add :message_history_cutoff_ms, :bigint, null: false, default: 0
    end
  end
end
