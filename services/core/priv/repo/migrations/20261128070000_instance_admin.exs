defmodule Kitsulan.Repo.Migrations.InstanceAdmin do
  use Ecto.Migration

  # Администрирование сервера (Ш9а): отключение учётной записи (Р125), срок жизни устройств (Р152),
  # восстановление через администратора (Р12), журнал инстанса (Р149).
  def change do
    alter table(:users) do
      add :deactivated_at, :utc_datetime_usec
    end

    alter table(:instance_settings) do
      # Забывать устройство без входа столько дней; 0 — никогда (Р152).
      add :device_ttl_days, :integer, null: false, default: 180
      # Срок журнала инстанса и сообществ (Р149).
      add :audit_log_days, :integer, null: false, default: 90

      # Сбросить доступ может администратор (Р12, по умолчанию — да).
      add :admin_recovery, :boolean, null: false, default: true
    end

    # Код, выданный администратором при сбросе доступа, действует сутки (П2); свои коды — бессрочно.
    alter table(:recovery_codes) do
      add :expires_at, :utc_datetime_usec
    end

    # Журнал (Р149): одна таблица с областью — инстанс (scope_id 0) или сообщество.
    create table(:audit_log, primary_key: false) do
      add :id, :bigint, primary_key: true
      # 1 — инстанс, 2 — сообщество.
      add :scope, :smallint, null: false
      add :scope_id, :bigint, null: false, default: 0
      # Кто: человек; нет — сам сервер.
      add :actor_id, :bigint
      # 1 — команда (Connect), 2 — CLI на сервере.
      add :source, :smallint, null: false
      add :kind, :text, null: false
      add :target_kind, :text, null: false, default: ""
      add :target_id, :bigint, null: false, default: 0
      add :reason, :text, null: false, default: ""

      # «Было → стало»: {"поле": [было, стало]}, без адресов и личных данных.
      add :changes, :map, null: false, default: %{}
      add :inserted_at, :utc_datetime_usec, null: false
    end

    # Журнал читается по области, новые первыми (`Audit.entries/2`: порядок по id).
    create index(:audit_log, [:scope, :scope_id, :id])
    create constraint(:audit_log, :scope, check: "scope IN (1, 2)")
    create constraint(:audit_log, :source, check: "source BETWEEN 1 AND 4")
    create index(:audit_log, [:inserted_at])
  end
end
