defmodule Kitsulan.Repo.Migrations.DatabaseSpotFixes do
  use Ecto.Migration

  # Точечные правки базы до Ш5.3 — вариант А разбора `docs/REVIEW_db.md` (§ 2, § 6).
  def change do
    # Маршрут к писателю приходит из запроса, а не из строки; столбец тянул
    # каскад удаления сообщества по всей таблице сообщений без индекса (§ 2.1).
    alter table(:messages) do
      remove :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all)
    end

    # Реакция и закреп переписывают строку сообщения: запас места на странице
    # даёт Postgres обновить её на месте, не трогая индексы (§ 2.3).
    execute "ALTER TABLE messages SET (fillfactor = 90)",
            "ALTER TABLE messages RESET (fillfactor)"

    # Внешние ключи без индекса: каскад и выборки по ним читали таблицу целиком
    # (§ 2.2). Индекс по автору сообщения — вместе с удалением учётной записи (§ 7.13).
    create index(:message_reactions, [:user_id])
    create index(:read_states, [:channel_id])
    create index(:notification_settings, [:channel_id])
    create index(:member_roles, [:role_id])
    create index(:direct_participants, [:peer_id])

    # Мягкое удаление (§ 7.3): строка остаётся, пока уборка не сотрёт её
    # содержимое порциями (Kitsulan.Janitor).
    alter table(:guilds) do
      add :deleted_at, :utc_datetime_usec
    end

    alter table(:channels) do
      add :deleted_at, :utc_datetime_usec
    end
  end
end
