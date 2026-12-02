defmodule Kitsulan.Repo.Migrations.Guilds do
  use Ecto.Migration

  # Сообщества: роли, участие, баны (Ш5.3а). Каналы — в следующей миграции.
  def change do
    create table(:guilds, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :name, :text, null: false
      add :description, :text, null: false, default: ""
      add :icon_blake3, :blake3
      add :owner_id, references(:users, type: :bigint, on_delete: :restrict), null: false

      # Уровень уведомлений для тех, кто не выбрал свой (Р45).
      add :default_notification_level, :smallint, null: false, default: 0
      # Пауза инвайтов (Р44).
      add :invites_paused, :boolean, null: false, default: false

      # Мягкое удаление (Р85): уборка стирает сообщество порциями.
      add :deleted_at, :timestamptz
      timestamps(type: :timestamptz)
    end

    # @everyone — роль с id гильдии.
    create table(:roles, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :color, :integer, null: false, default: 0
      add :position, :integer, null: false, default: 0
      add :permissions, :bigint, null: false, default: 0
      add :hoist, :boolean, null: false, default: false
      add :mentionable, :boolean, null: false, default: false
      timestamps(type: :timestamptz)
    end

    create index(:roles, [:guild_id])
    create index(:guilds, [:owner_id])
    create index(:guilds, [:deleted_at], where: "deleted_at IS NOT NULL")

    create constraint(:guilds, :default_notification_level,
             check: "default_notification_level BETWEEN 0 AND 3"
           )

    # Участие. На него ссылаются роли участника, прочитанное и настройки
    # уведомлений сообщества: выход уносит их каскадом.
    create table(:members, primary_key: false) do
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :user_id, references(:users, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :nickname, :text, null: false, default: ""
      add :joined_at, :timestamptz, null: false

      # Рубеж вступления (Р313): сообщения сообщества с id меньше — до вступления, прочитаны. Id
      # сообщений могут опережать часы, поэтому отсчёт — не от `joined_at`.
      add :joined_id, :bigint, null: false
    end

    create index(:members, [:user_id])

    create table(:member_roles, primary_key: false) do
      add :guild_id, :bigint, null: false, primary_key: true

      add :user_id,
          references(:members,
            column: :user_id,
            type: :bigint,
            with: [guild_id: :guild_id],
            on_delete: :delete_all
          ),
          null: false,
          primary_key: true

      add :role_id, references(:roles, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true
    end

    create index(:member_roles, [:role_id])

    create table(:bans, primary_key: false) do
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :user_id, references(:users, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :reason, :text, null: false, default: ""
      add :banned_by_id, references(:users, type: :bigint, on_delete: :nilify_all)
      timestamps(type: :timestamptz, updated_at: false)
    end

    create index(:bans, [:user_id])
    create index(:bans, [:banned_by_id])
  end
end
