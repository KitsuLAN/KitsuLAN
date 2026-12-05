defmodule Kitsulan.Repo.Migrations.MemberDmsDisabled do
  use Ecto.Migration

  # «Запретить личные сообщения от участников» (паритет 2.3, Р364): сообщество с флажком не считается общим, чтобы
  # писать и звонить в личном канале (Р25). Открыть канал по нему можно — участники и так видят друг друга (Р50),
  # как у Fluxer: он проверяет только отправку и звонок.
  #
  # Совместимо с прежним кодом (Р354): колонка с умолчанием, новая функция, прежние функции с той же подписью.
  def up do
    execute "ALTER TABLE guilds ADD COLUMN member_dms_disabled boolean NOT NULL DEFAULT false"

    # Есть ли у двоих общее сообщество, где личные сообщения от участников не запрещены.
    execute """
    CREATE FUNCTION direct_dm_guild(p_a bigint, p_b bigint) RETURNS boolean
      LANGUAGE sql STABLE AS $$
      SELECT EXISTS (
        SELECT 1 FROM members x
        JOIN guilds g ON g.id = x.guild_id AND g.deleted_at IS NULL AND NOT g.member_dms_disabled
        JOIN members y ON y.guild_id = x.guild_id AND y.user_id = p_b
        WHERE x.user_id = p_a)
    $$
    """

    execute can_send("direct_dm_guild")
    execute deliverable("direct_dm_guild")
  end

  # Как в `DirectReadFunctions`, с проверкой общего сообщества `shared`.
  defp can_send(shared) do
    """
    CREATE OR REPLACE FUNCTION direct_can_send(p_user bigint, p_peer bigint) RETURNS boolean
      LANGUAGE sql STABLE AS $$
      SELECT #{shared}(p_user, p_peer) AND NOT EXISTS (
        SELECT 1 FROM blocks b WHERE b.user_id = p_user AND b.blocked_id = p_peer AND b.blocked)
    $$
    """
  end

  defp deliverable(shared) do
    """
    CREATE OR REPLACE FUNCTION direct_deliverable(p_a bigint, p_b bigint) RETURNS boolean
      LANGUAGE sql STABLE AS $$
      SELECT #{shared}(p_a, p_b) AND NOT EXISTS (
        SELECT 1 FROM blocks b
        WHERE b.blocked AND ((b.user_id = p_a AND b.blocked_id = p_b)
                             OR (b.user_id = p_b AND b.blocked_id = p_a)))
    $$
    """
  end

  def down do
    execute can_send("direct_shared_guild")
    execute deliverable("direct_shared_guild")
    execute "DROP FUNCTION direct_dm_guild(bigint, bigint)"
    execute "ALTER TABLE guilds DROP COLUMN member_dms_disabled"
  end
end
