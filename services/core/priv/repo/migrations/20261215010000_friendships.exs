defmodule Kitsulan.Repo.Migrations.Friendships do
  use Ecto.Migration

  def up do
    execute """
    CREATE TABLE friendships (
      low_id bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      high_id bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      requested_by bigint,
      since timestamptz NOT NULL DEFAULT now(),
      low_nick varchar(32),
      high_nick varchar(32),
      PRIMARY KEY (low_id, high_id),
      CHECK (low_id < high_id),
      CHECK (requested_by IN (low_id, high_id))
    )
    """

    execute "CREATE INDEX friendships_high ON friendships(high_id, low_id)"

    execute """
    CREATE FUNCTION direct_friends(a bigint, b bigint) RETURNS boolean LANGUAGE sql STABLE AS $$
      SELECT EXISTS (SELECT 1 FROM friendships
        WHERE low_id = least(a,b) AND high_id = greatest(a,b) AND requested_by IS NULL)
    $$
    """

    execute "SELECT grant_app_role()"
    direct(true)
  end

  def down do
    direct(false)
    execute "DROP FUNCTION direct_friends(bigint,bigint)"
    execute "DROP TABLE friendships"
  end

  defp direct(enabled) do
    friends = if enabled, do: "direct_friends(p_user,p_peer) OR ", else: ""

    execute """
    CREATE OR REPLACE FUNCTION direct_can_send(p_user bigint, p_peer bigint) RETURNS boolean
      LANGUAGE sql STABLE AS $$
      SELECT (#{friends}direct_dm_guild(p_user,p_peer)) AND NOT EXISTS (
        SELECT 1 FROM blocks b WHERE b.user_id=p_user AND b.blocked_id=p_peer AND b.blocked)
    $$
    """

    execute """
    CREATE OR REPLACE FUNCTION direct_deliverable(p_a bigint, p_b bigint) RETURNS boolean
      LANGUAGE sql STABLE AS $$
      SELECT direct_can_send(p_a,p_b) AND NOT EXISTS (
        SELECT 1 FROM blocks b WHERE b.user_id=p_b AND b.blocked_id=p_a AND b.blocked)
    $$
    """
  end
end
