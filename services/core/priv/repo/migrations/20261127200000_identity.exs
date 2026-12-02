defmodule Kitsulan.Repo.Migrations.Identity do
  use Ecto.Migration

  # Схема написана заново вокруг потоков (Ш5.3а, Р94; до релиза — без переноса
  # данных, Р18). Здесь — инстанс и личность (Р8, Р11, Р28).
  def change do
    # Адрес файла (BLAKE3, Р311) — ровно 32 байта: проверяет сама база, во всех таблицах.
    execute "CREATE DOMAIN blake3 AS bytea CHECK (octet_length(VALUE) = 32)", "DROP DOMAIN blake3"

    # Настройки инстанса — ровно одна строка.
    create table(:instance_settings, primary_key: false) do
      add :id, :smallint, primary_key: true, default: 1
      add :name, :text, null: false
      add :registration_mode, :smallint, null: false
      add :setup_completed_at, :utc_datetime_usec
      # Срок журнала изменений каналов (Р38).
      add :change_log_days, :integer, null: false, default: 30
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:instance_settings, :single_row, check: "id = 1")

    create constraint(:instance_settings, :registration_mode,
             check: "registration_mode IN (1, 2, 3)"
           )

    # Пользователь = Snowflake ID; имя пользователя и прочее — меняемые атрибуты.
    create table(:users, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :username, :text, null: false
      add :display_name, :text, null: false, default: ""
      add :avatar_blake3, :blake3
      add :flags, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:users, [:username])

    # Имя — без учёта регистра (Р11, Р312): ядро хранит его в нижнем регистре, база это проверяет, так
    # что «Fox» и «fox» — одно имя и в обход ядра. Удалённая учётная запись — `deleted-<id>`: дефиса в
    # живых именах нет, ни с кем не совпадёт (Р77).
    create constraint(:users, :username_form,
             check: "username ~ '^[a-z0-9._]{2,32}$' OR username ~ '^deleted-[0-9]+$'"
           )

    # Способы входа и восстановления; пароль — не больше одного.
    create table(:credentials, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :kind, :smallint, null: false
      add :secret, :text
      add :label, :text, null: false, default: ""
      add :can_login, :boolean, null: false, default: true
      add :can_recover, :boolean, null: false, default: false
      add :last_used_at, :utc_datetime_usec
      # Когда сменили секрет — для «пароль изменён …».
      add :secret_changed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:credentials, [:user_id])
    create constraint(:credentials, :kind, check: "kind BETWEEN 1 AND 5")

    create unique_index(:credentials, [:user_id],
             where: "kind = 1",
             name: :credentials_one_password
           )

    # Коды восстановления: хеши; использованные убирает уборка через 30 дней.
    create table(:recovery_codes, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :code_hash, :binary, null: false, primary_key: true
      add :used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:recovery_codes, [:used_at], where: "used_at IS NOT NULL")

    # Устройство = сессия; отозванные убирает уборка через 30 дней.
    create table(:devices, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :name, :text, null: false, default: ""
      add :client_kind, :smallint, null: false, default: 0
      add :client_version, :text, null: false, default: ""
      add :token_hash, :binary, null: false
      add :last_seen_at, :utc_datetime_usec, null: false
      add :revoked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:devices, [:token_hash])
    create index(:devices, [:user_id])
    create constraint(:devices, :client_kind, check: "client_kind BETWEEN 0 AND 4")
    # Уборка (Р311): забытые по сроку и отозванные давно.
    create index(:devices, [:last_seen_at], where: "revoked_at IS NULL")
    create index(:devices, [:revoked_at], where: "revoked_at IS NOT NULL")

    # Приглашения на инстанс (Р28): хранится хеш кода.
    create table(:instance_invites, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :code_hash, :binary, null: false
      add :created_by_id, references(:users, type: :bigint, on_delete: :nilify_all)
      add :expires_at, :utc_datetime_usec
      add :max_uses, :integer, null: false, default: 0
      add :uses, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:instance_invites, [:code_hash])
    create index(:instance_invites, [:created_by_id])
    create index(:instance_invites, [:expires_at], where: "expires_at IS NOT NULL")

    # Ключи идемпотентности создающих команд (transport.md § 1.2), 24 часа.
    create table(:idempotency_keys, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :key, :text, null: false, primary_key: true
      add :procedure, :text, null: false
      add :request_hash, :binary, null: false
      add :response, :binary
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:idempotency_keys, [:inserted_at])
  end
end
