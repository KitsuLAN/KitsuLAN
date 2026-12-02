defmodule Kitsulan.Repo.Migrations.DirectReadFunctions do
  use Ecto.Migration

  # Проверки личного канала (Р311, шаг 5) — функциями, чтобы список каналов, пересчёт в сессии и отправка
  # проверяли их в том же запросе, а не двумя на каждого собеседника. Решение, что с ними делать, — в ядре.
  def change do
    # Есть ли у двоих общее сообщество (не удалённое).
    execute(
      """
      CREATE FUNCTION direct_shared_guild(p_a bigint, p_b bigint) RETURNS boolean
        LANGUAGE sql STABLE AS $$
        SELECT EXISTS (
          SELECT 1 FROM members x
          JOIN guilds g ON g.id = x.guild_id AND g.deleted_at IS NULL
          JOIN members y ON y.guild_id = x.guild_id AND y.user_id = p_b
          WHERE x.user_id = p_a)
      $$
      """,
      "DROP FUNCTION direct_shared_guild(bigint, bigint)"
    )

    # Что показать человеку (`can_send`): общее сообщество и он сам не заблокировал собеседника;
    # блокировку со стороны собеседника поле не выдаёт.
    execute(
      """
      CREATE FUNCTION direct_can_send(p_user bigint, p_peer bigint) RETURNS boolean
        LANGUAGE sql STABLE AS $$
        SELECT direct_shared_guild(p_user, p_peer) AND NOT EXISTS (
          SELECT 1 FROM blocks b WHERE b.user_id = p_user AND b.blocked_id = p_peer AND b.blocked)
      $$
      """,
      "DROP FUNCTION direct_can_send(bigint, bigint)"
    )

    # Дойдёт ли сообщение: общее сообщество и никто из двоих не заблокировал другого.
    execute(
      """
      CREATE FUNCTION direct_deliverable(p_a bigint, p_b bigint) RETURNS boolean
        LANGUAGE sql STABLE AS $$
        SELECT direct_shared_guild(p_a, p_b) AND NOT EXISTS (
          SELECT 1 FROM blocks b
          WHERE b.blocked AND ((b.user_id = p_a AND b.blocked_id = p_b)
                               OR (b.user_id = p_b AND b.blocked_id = p_a)))
      $$
      """,
      "DROP FUNCTION direct_deliverable(bigint, bigint)"
    )
  end
end
