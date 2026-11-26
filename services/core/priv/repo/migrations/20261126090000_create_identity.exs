defmodule Kitsulan.Repo.Migrations.CreateIdentity do
  use Ecto.Migration

  # Ш2: инстанс, личность, вход (docs/REWORK_PLAN.md, § 3; контракт —
  # proto/kitsulan/{instance,identity}/v1). Все id — Snowflake ядра.
  def change do
    # Одна строка на инстанс.
    create table(:instance_settings, primary_key: false) do
      add :id, :smallint, primary_key: true, default: 1
      add :name, :text, null: false
      # instance.v1.RegistrationMode
      add :registration_mode, :smallint, null: false
      add :setup_completed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:instance_settings, :single_row, check: "id = 1")

    create table(:users, primary_key: false) do
      add :id, :bigint, primary_key: true

      # Нормализованный (нижний регистр), уникален в инстансе (Р11, Р30).
      add :handle, :text, null: false
      add :display_name, :text, null: false, default: ""
      add :avatar_blake3, :binary
      # Маска identity.v1.UserFlag.
      add :flags, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:users, [:handle])

    create table(:credentials, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      # identity.v1.CredentialKind
      add :kind, :smallint, null: false

      # Пароль — строка Argon2id целиком (соль и параметры внутри).
      add :secret, :text
      add :label, :text, null: false, default: ""
      add :can_login, :boolean, null: false, default: true
      add :can_recover, :boolean, null: false, default: false
      add :last_used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:credentials, [:user_id])

    create unique_index(:credentials, [:user_id],
             where: "kind = 1",
             name: :credentials_one_password
           )

    # Коды высокой энтропии: в базе только SHA-256.
    create table(:recovery_codes, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :code_hash, :binary, null: false, primary_key: true
      add :used_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    # Устройство = сессия. В базе только SHA-256 токена.
    create table(:devices, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), null: false
      add :name, :text, null: false, default: ""
      # common.v1.ClientKind
      add :client_kind, :smallint, null: false, default: 0
      add :client_version, :text, null: false, default: ""
      add :token_hash, :binary, null: false
      add :last_seen_at, :utc_datetime_usec, null: false
      add :revoked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:devices, [:token_hash])
    create index(:devices, [:user_id])

    create table(:instance_invites, primary_key: false) do
      add :id, :bigint, primary_key: true
      add :code_hash, :binary, null: false
      add :created_by_id, references(:users, type: :bigint, on_delete: :nilify_all)
      add :expires_at, :utc_datetime_usec
      # 0 — без предела.
      add :max_uses, :integer, null: false, default: 0
      add :uses, :integer, null: false, default: 0
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:instance_invites, [:code_hash])

    # Idempotency-Key создающих команд (docs/contracts/transport.md § 1.2).
    create table(:idempotency_keys, primary_key: false) do
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :key, :text, null: false, primary_key: true
      add :procedure, :text, null: false
      add :request_hash, :binary, null: false
      # Пусто, пока первый запрос выполняется.
      add :response, :binary
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:idempotency_keys, [:inserted_at])
  end
end
