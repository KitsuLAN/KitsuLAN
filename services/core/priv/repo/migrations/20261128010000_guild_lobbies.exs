defmodule Kitsulan.Repo.Migrations.GuildLobbies do
  use Ecto.Migration

  # Лобби сообщества (Ш5.4в2, Р169): своя версия рядом со структурой — строка
  # на сообщество с версией и страницей целиком (`page.v1.Page`). Нет строки —
  # лобби не настраивали, клиент собирает его сам (Р172).
  def change do
    create table(:guild_lobbies, primary_key: false) do
      add :guild_id, references(:guilds, on_delete: :delete_all), primary_key: true
      add :version, :bigint, null: false
      add :page, :binary, null: false
      add :updated_by, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime_usec)
    end

    create index(:guild_lobbies, [:updated_by])
  end
end
