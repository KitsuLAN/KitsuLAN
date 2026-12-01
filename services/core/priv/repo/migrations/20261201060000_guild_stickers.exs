defmodule Kitsulan.Repo.Migrations.GuildStickers do
  use Ecto.Migration

  # Стикеры сообщества (Р292): картинка — BLAKE3 в `kitsulan:instance`; у сообщения — какие стикеры
  # и какими они были при отправке.
  def change do
    create table(:guild_stickers, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :description, :text, null: false, default: ""
      add :tags, {:array, :text}, null: false, default: []
      add :blake3, :binary, null: false
      add :animated, :boolean, null: false, default: false
      add :creator_id, :bigint
      timestamps(type: :utc_datetime_usec)
    end

    create index(:guild_stickers, [:guild_id])

    alter table(:messages) do
      add :stickers, {:array, :map}, null: false, default: []
    end
  end
end
