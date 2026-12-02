defmodule Kitsulan.Repo.Migrations.Channels do
  use Ecto.Migration

  # Каналы (Р84): общая строка потока и свои таблицы двух видов (Ш5.3а).
  def change do
    # Поток канала: на него ссылаются сообщения, голова потока, журнал,
    # прочитанное и настройки уведомлений. Вид: 1 — канал сообщества,
    # 2 — личный.
    create table(:channels, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :kind, :smallint, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    # Канал сообщества. Вид: 1 — текстовый, 2 — голосовой, 3 — категория.
    create table(:guild_channels, primary_key: false) do
      add :id, references(:channels, type: :bigint, on_delete: :delete_all), primary_key: true
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), null: false
      add :parent_id, references(:guild_channels, type: :bigint, on_delete: :nilify_all)
      add :kind, :smallint, null: false
      add :name, :text, null: false
      add :topic, :text, null: false, default: ""
      add :position, :integer, null: false, default: 0

      # Публичный архив (Р40, Р47): открыт с public_since_ms; 0 — вся история.
      add :public_archive, :boolean, null: false, default: false
      add :public_since_ms, :bigint, null: false, default: 0
      add :nsfw, :boolean, null: false, default: false
      # Медленный режим (Р44); 0 — выключен.
      add :slowmode_ms, :integer, null: false, default: 0

      # Мягкое удаление (Р85): сообщения стирает уборка порциями.
      add :deleted_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:guild_channels, [:guild_id])
    create index(:guild_channels, [:parent_id])
    create index(:guild_channels, [:deleted_at], where: "deleted_at IS NOT NULL")
    create constraint(:channels, :kind, check: "kind IN (1, 2)")
    create constraint(:guild_channels, :kind, check: "kind BETWEEN 1 AND 4")

    create table(:permission_overwrites, primary_key: false) do
      add :channel_id, references(:guild_channels, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      # 1 — роль, 2 — участник.
      add :target, :smallint, null: false, primary_key: true
      add :target_id, :bigint, null: false, primary_key: true
      add :allow, :bigint, null: false, default: 0
      add :deny, :bigint, null: false, default: 0
    end

    # Цель — роль или участник (Р311): из пары `target`/`target_id` — вычисляемые `role_id` и `user_id`
    # с внешними ключами. Удаление роли или человека уносит их переопределения каскадом; несуществующую
    # цель база не примет.
    create constraint(:permission_overwrites, :target, check: "target IN (1, 2)")

    execute(
      """
      ALTER TABLE permission_overwrites
        ADD COLUMN role_id bigint GENERATED ALWAYS AS (CASE WHEN target = 1 THEN target_id END) STORED
          REFERENCES roles (id) ON DELETE CASCADE,
        ADD COLUMN user_id bigint GENERATED ALWAYS AS (CASE WHEN target = 2 THEN target_id END) STORED
          REFERENCES users (id) ON DELETE CASCADE
      """,
      "ALTER TABLE permission_overwrites DROP COLUMN role_id, DROP COLUMN user_id"
    )

    create index(:permission_overwrites, [:role_id], where: "role_id IS NOT NULL")
    create index(:permission_overwrites, [:user_id], where: "user_id IS NOT NULL")

    create table(:guild_invites, primary_key: false) do
      add :code, :text, primary_key: true
      add :guild_id, references(:guilds, type: :bigint, on_delete: :delete_all), null: false
      add :channel_id, references(:guild_channels, type: :bigint, on_delete: :nilify_all)
      add :inviter_id, references(:users, type: :bigint, on_delete: :nilify_all)
      add :expires_at, :utc_datetime_usec
      add :max_uses, :integer, null: false, default: 0
      add :uses, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create index(:guild_invites, [:guild_id])
    create index(:guild_invites, [:channel_id])
    create index(:guild_invites, [:inviter_id])
    create index(:guild_invites, [:expires_at], where: "expires_at IS NOT NULL")

    # Личный канал (Р25): упорядоченная пара — один канал на двоих.
    create table(:direct_channels, primary_key: false) do
      add :id, references(:channels, type: :bigint, on_delete: :delete_all), primary_key: true
      add :low_user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :high_user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
    end

    create constraint(:direct_channels, :ordered_pair, check: "low_user_id < high_user_id")
    create unique_index(:direct_channels, [:low_user_id, :high_user_id])
    create index(:direct_channels, [:high_user_id])

    # Участник личного канала глазами себя: видит ли канал (собеседник — с
    # первого сообщения), отсчёт непрочитанного. Уведомления — в общей
    # таблице настроек канала.
    create table(:direct_participants, primary_key: false) do
      add :channel_id, references(:direct_channels, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :peer_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :visible, :boolean, null: false, default: false
      add :joined_at, :utc_datetime_usec, null: false
    end

    create unique_index(:direct_participants, [:user_id, :peer_id])
    create index(:direct_participants, [:peer_id])
  end
end
