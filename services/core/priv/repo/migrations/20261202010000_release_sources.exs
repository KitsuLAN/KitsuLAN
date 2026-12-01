defmodule Kitsulan.Repo.Migrations.ReleaseSources do
  use Ecto.Migration

  # Зеркала публичного сообщества (Р307, В3): адреса узлов-зеркал и номер подписанного списка.
  def change do
    create table(:release_sources, primary_key: false) do
      add :guild_id, :bigint, null: false, primary_key: true
      add :mirrors, {:array, :text}, null: false, default: []
      add :seq, :bigint, null: false
      timestamps(type: :utc_datetime_usec)
    end
  end
end
