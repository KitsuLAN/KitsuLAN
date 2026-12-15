defmodule Kitsulan.Repo.Migrations.IncomingDmPrivacy do
  use Ecto.Migration

  # Настройки получателя не раскрываются через can_send или причину общего отказа.
  # AccountFields хранит поле как [значение, время изменения].
  def up do
    execute """
    CREATE OR REPLACE FUNCTION direct_deliverable(p_a bigint, p_b bigint) RETURNS boolean
      LANGUAGE sql STABLE AS $$
      SELECT NOT EXISTS (
        SELECT 1 FROM blocks b WHERE b.blocked AND
          ((b.user_id=p_a AND b.blocked_id=p_b) OR (b.user_id=p_b AND b.blocked_id=p_a))
      ) AND (direct_friends(p_a,p_b) OR EXISTS (
        SELECT 1 FROM members x
        JOIN guilds g ON g.id=x.guild_id AND g.deleted_at IS NULL AND NOT g.member_dms_disabled
        JOIN members y ON y.guild_id=x.guild_id AND y.user_id=p_b
        LEFT JOIN user_settings s ON s.user_id=p_b
        WHERE x.user_id=p_a AND NOT (
          COALESCE(s.fields #> '{restricted_guilds,0}', '[]'::jsonb) @> jsonb_build_array(x.guild_id)
        )
      ))
    $$
    """
  end

  def down do
    execute """
    CREATE OR REPLACE FUNCTION direct_deliverable(p_a bigint, p_b bigint) RETURNS boolean
      LANGUAGE sql STABLE AS $$
      SELECT direct_can_send(p_a,p_b) AND NOT EXISTS (
        SELECT 1 FROM blocks b WHERE b.user_id=p_b AND b.blocked_id=p_a AND b.blocked)
    $$
    """
  end
end
