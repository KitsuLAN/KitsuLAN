defmodule Kitsulan.Repo.Migrations.CreateNotificationSettings do
  use Ecto.Migration

  # Ш4.4: уведомления по гильдиям и каналам (Р45), офлайн-действие по времени (Р23).
  def change do
    # Уровень по умолчанию для участников гильдии; 0 — как ALL.
    alter table(:guilds) do
      add :default_notification_level, :smallint, null: false, default: 0
    end

    # Строка — настройка пользователя для гильдии целиком (channel_id NULL) или
    # одного её канала. Уходит вместе с участием в гильдии и с каналом.
    create table(:notification_settings, primary_key: false) do
      add :guild_id, :bigint, null: false

      add :user_id,
          references(:members,
            column: :user_id,
            type: :bigint,
            with: [guild_id: :guild_id],
            on_delete: :delete_all
          ),
          null: false

      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all)
      add :level, :smallint, null: false, default: 0
      add :muted, :boolean, null: false, default: false
      add :muted_until_ms, :bigint, null: false, default: 0
      add :suppress_everyone, :boolean, null: false, default: false
      add :suppress_roles, :boolean, null: false, default: false
      add :hide_unread_badge, :boolean, null: false, default: false

      # Время действия последнего применённого изменения (issued_at_ms).
      add :updated_at_ms, :bigint, null: false
    end

    # Одна настройка на цель; NULL канала — тоже значение (гильдия целиком).
    create unique_index(:notification_settings, [:user_id, :guild_id, :channel_id],
             nulls_distinct: false,
             name: :notification_settings_target
           )
  end
end
