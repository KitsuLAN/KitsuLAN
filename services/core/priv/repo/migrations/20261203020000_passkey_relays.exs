defmodule Kitsulan.Repo.Migrations.PasskeyRelays do
  use Ecto.Migration

  # Ответ ключа через ядро (Р334): приложение просит, браузер любого устройства отвечает ключом на
  # странице `/passkey?relay=<код>`, приложение забирает ответ опросом с секретом. Живёт 5 минут;
  # просроченные убирает уборка. Код и секрет опроса — хешами. Варианты и ответ ключа — сообщения
  # контракта в двоичном виде; ответ годится один раз и только до конца своего вызова, опрос забирает
  # его и гасит строку. Права рабочей роли (Р314) — по умолчанию: таблица не поток канала.
  def change do
    create table(:passkey_relays, primary_key: false) do
      add :code_hash, :binary, primary_key: true
      add :poll_secret_hash, :binary, null: false

      # 1 — `get` (вход, подтверждение), 2 — `create` (новый ключ).
      add :kind, :smallint, null: false
      add :challenge_hash, :binary, null: false
      add :options, :binary, null: false

      # Кто просит — со слов приложения, адрес — каким его видит ядро.
      add :device_name, :text, null: false, default: ""
      add :client_kind, :smallint, null: false, default: 0
      add :client_version, :text, null: false, default: ""
      add :remote_ip, :text, null: false, default: ""

      add :lookups, :smallint, null: false, default: 0
      add :response, :binary

      add :expires_at, :timestamptz, null: false
      timestamps(type: :timestamptz, updated_at: false)
    end

    create constraint(:passkey_relays, :kind, check: "kind BETWEEN 1 AND 2")
    create index(:passkey_relays, [:expires_at])
  end
end
