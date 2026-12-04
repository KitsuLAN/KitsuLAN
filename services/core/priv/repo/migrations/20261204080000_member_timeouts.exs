defmodule Kitsulan.Repo.Migrations.MemberTimeouts do
  use Ecto.Migration

  # Тайм-ауты участников (паритет 2.2). Своя таблица, не колонка участника: тайм-аут держится, когда человек
  # вышел или его исключили, и снова действует, если он вернулся, — как у Fluxer. Право
  # `moderate_members` (бит 34) — новая возможность: миграция его не выдаёт (правило Р361).
  #
  # Совместимо с прежним кодом (Р354): только новая таблица.
  def up do
    execute """
    CREATE TABLE member_timeouts (
      guild_id bigint NOT NULL REFERENCES guilds (id) ON DELETE CASCADE,
      user_id bigint NOT NULL REFERENCES users (id) ON DELETE CASCADE,
      until timestamptz NOT NULL,
      reason text NOT NULL DEFAULT '',
      set_by_id bigint REFERENCES users (id) ON DELETE SET NULL,
      inserted_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (guild_id, user_id)
    )
    """

    execute "CREATE INDEX member_timeouts_until ON member_timeouts (until)"
    execute "SELECT grant_app_role()"
  end

  # Помощники — до `down/0`: проверка совместимых миграций (Р354) читает всё до него.

  # `moderate_members` — бит 34.
  defp moderate_bit, do: Bitwise.bsl(1, 34)

  def down do
    execute "DROP TABLE member_timeouts"

    execute "UPDATE roles SET permissions = permissions & ~#{moderate_bit()} WHERE permissions & #{moderate_bit()} <> 0"

    execute "UPDATE permission_overwrites SET allow = allow & ~#{moderate_bit()}, deny = deny & ~#{moderate_bit()}"
  end
end
