defmodule Kitsulan.Repo.Migrations.GuildAuditLog do
  use Ecto.Migration

  # Журнал действий сообщества (паритет 2.1, Р149, Р363): у записи — имя цели на момент действия (запись
  # читается и после удаления цели) и подробности (канал, количество, чьё переопределение, инвайт…); фильтры
  # журнала — по тому, кто действовал, и по виду действия. Право `view_audit_log` (бит 35) — новая
  # возможность: миграция его не выдаёт (правило Р361).
  #
  # Совместимо с прежним кодом (Р354): новые колонки со значением по умолчанию и индексы.
  def up do
    execute """
    ALTER TABLE audit_log
      ADD COLUMN target_name text NOT NULL DEFAULT '',
      ADD COLUMN options jsonb NOT NULL DEFAULT '{}'
    """

    execute "CREATE INDEX audit_log_actor ON audit_log (scope, scope_id, actor_id, id)"
    execute "CREATE INDEX audit_log_kind ON audit_log (scope, scope_id, kind, id)"
    execute "SELECT grant_app_role()"
  end

  # Помощники — до `down/0`: проверка совместимых миграций (Р354) читает всё до него.

  # `view_audit_log` — бит 35.
  defp view_bit, do: Bitwise.bsl(1, 35)

  def down do
    execute "DROP INDEX audit_log_kind"
    execute "DROP INDEX audit_log_actor"
    execute "ALTER TABLE audit_log DROP COLUMN options, DROP COLUMN target_name"

    execute "UPDATE roles SET permissions = permissions & ~#{view_bit()} WHERE permissions & #{view_bit()} <> 0"

    execute "UPDATE permission_overwrites SET allow = allow & ~#{view_bit()}, deny = deny & ~#{view_bit()}"
  end
end
