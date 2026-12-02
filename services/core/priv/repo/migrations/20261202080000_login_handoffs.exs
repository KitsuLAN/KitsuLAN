defmodule Kitsulan.Repo.Migrations.LoginHandoffs do
  use Ecto.Migration

  # Вход с другого устройства (Ш5.5, Р29): новое устройство просит, устройство с сессией подтверждает.
  # Живёт 5 минут; просроченные убирает уборка. Код и секрет опроса — хешами; токен сессии здесь не
  # лежит: его создаёт опрос с секретом, когда вход подтверждён. Права рабочей роли (Р314) — по
  # умолчанию: таблица не поток канала.
  def change do
    create table(:login_handoffs, primary_key: false) do
      add :code_hash, :binary, primary_key: true
      add :poll_secret_hash, :binary, null: false

      # Новое устройство — с его слов, адрес — каким его видит ядро.
      add :device_name, :text, null: false, default: ""
      add :client_kind, :smallint, null: false, default: 0
      add :client_version, :text, null: false, default: ""
      add :remote_ip, :text, null: false, default: ""

      # Кто последним смотрел сведения: подтвердить или отклонить может только он.
      add :viewer_id, references(:users, type: :bigint, on_delete: :delete_all)
      add :lookups, :smallint, null: false, default: 0

      # 0 — ждёт, 1 — подтверждён (`approver_id` — кем и с какого устройства), 2 — отклонён.
      add :state, :smallint, null: false, default: 0
      add :approver_id, references(:users, type: :bigint, on_delete: :delete_all)
      add :approver_device_id, :bigint

      add :expires_at, :timestamptz, null: false
      timestamps(type: :timestamptz, updated_at: false)
    end

    create constraint(:login_handoffs, :state, check: "state BETWEEN 0 AND 2")

    create constraint(:login_handoffs, :approved,
             check: "(state = 1) = (approver_id IS NOT NULL)"
           )

    create index(:login_handoffs, [:expires_at])
  end
end
