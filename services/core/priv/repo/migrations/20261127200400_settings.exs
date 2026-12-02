defmodule Kitsulan.Repo.Migrations.Settings do
  use Ecto.Migration

  # Настройки аккаунта, уведомления и блокировки (Ш5.3а).
  def change do
    # Настройки аккаунта (Р46): поля — «последний выигрывает» по каждому полю,
    # блок предпочтений клиента — с версией.
    create table(:user_settings, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :fields, :map, null: false, default: fragment("'{}'::jsonb")
      add :preferences, :binary
      add :preferences_version, :bigint, null: false, default: 0

      # Время действия последней применённой правки — побеждает позднее; пусто — не правили.
      add :updated_at, :timestamptz
    end

    # Уведомления (Р45, Р52): сообщества (`channel_id` NULL), его канала или
    # личного канала (`guild_id` NULL). Настройки сообщества и его каналов
    # уходят с выходом — каскадом через участие.
    create table(:notification_settings, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :guild_id, :bigint
      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all)
      add :level, :smallint, null: false, default: 0
      add :muted, :boolean, null: false, default: false
      # Заглушено до; пусто — без срока.
      add :muted_until, :timestamptz
      add :suppress_everyone, :boolean, null: false, default: false
      add :suppress_roles, :boolean, null: false, default: false
      add :hide_unread_badge, :boolean, null: false, default: false
      add :hide_muted_channels, :boolean, null: false, default: false
      # Категория свёрнута в списке каналов.
      add :collapsed, :boolean, null: false, default: false
      add :updated_at, :timestamptz, null: false
    end

    create constraint(:notification_settings, :has_target,
             check: "guild_id IS NOT NULL OR channel_id IS NOT NULL"
           )

    create unique_index(:notification_settings, [:user_id, :guild_id, :channel_id],
             nulls_distinct: false,
             name: :notification_settings_target
           )

    create index(:notification_settings, [:channel_id])
    create constraint(:notification_settings, :level, check: "level BETWEEN 0 AND 3")

    execute """
            ALTER TABLE notification_settings ADD CONSTRAINT notification_settings_member_fkey
            FOREIGN KEY (guild_id, user_id) REFERENCES members (guild_id, user_id)
            ON DELETE CASCADE
            """,
            "ALTER TABLE notification_settings DROP CONSTRAINT notification_settings_member_fkey"

    # Блокировки (Р49): строка остаётся после разблокировки — хранит время
    # действия для офлайн-очереди.
    create table(:blocks, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true

      add :blocked_id, references(:users, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :blocked, :boolean, null: false
      add :updated_at, :timestamptz, null: false
    end

    create index(:blocks, [:blocked_id], where: "blocked")
  end
end
