defmodule Kitsulan.Repo.Migrations.CreateBlocks do
  use Ecto.Migration

  # Ш4б: блокировки (Р25), офлайн-действие по времени (Р23).
  def change do
    # Строка остаётся и после разблокировки: хранит время последнего изменения.
    create table(:blocks, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true

      add :blocked_id, references(:users, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :blocked, :boolean, null: false
      add :updated_at_ms, :bigint, null: false
    end

    # «Кто заблокировал автора» — при подсчёте упоминаний (Р49).
    create index(:blocks, [:blocked_id], where: "blocked")
  end
end
