defmodule Kitsulan.Repo.Migrations.GuildEmojis do
  use Ecto.Migration

  # Свои эмодзи сообщества (Р292): картинка — BLAKE3 в `kitsulan:instance`. Стёртое уборкой
  # сообщество уносит их каскадом, картинки отпускает уборка.
  def change do
    create table(:guild_emojis, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :blake3, :binary, null: false
      add :animated, :boolean, null: false, default: false
      add :creator_id, :bigint
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:guild_emojis, [:guild_id, :name])
  end
end
