defmodule Kitsulan.Repo.Migrations.DirectPins do
  use Ecto.Migration

  def change do
    alter table(:account_states) do
      add :pinned_direct_ids, {:array, :bigint}, null: false, default: []
    end
  end
end
