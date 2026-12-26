defmodule Kitsulan.Repo.Migrations.DirectGroups do
  use Ecto.Migration

  def change do
    create table(:direct_groups, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :owner_id, references(:users, type: :bigint), null: false
      add :name, :string, size: 100, default: "", null: false
      add :full_history, :boolean, default: false, null: false
    end

    create table(:direct_group_members, primary_key: false) do
      add :channel_id, references(:direct_groups, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :user_id, references(:users, type: :bigint), primary_key: true
      add :join_id, :bigserial, null: false
      add :history_floor, :bigint, null: false
    end

    create index(:direct_group_members, [:user_id])
  end
end
