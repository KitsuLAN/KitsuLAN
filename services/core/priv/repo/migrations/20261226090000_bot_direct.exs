defmodule Kitsulan.Repo.Migrations.BotDirect do
  use Ecto.Migration

  # NULL означает обычную пару. Для бота нельзя перейти к правилам ЛС участников.
  def up do
    execute """
    CREATE FUNCTION bot_dm_access(a bigint, b bigint) RETURNS boolean LANGUAGE sql STABLE AS $$
      SELECT CASE WHEN EXISTS (SELECT 1 FROM users WHERE id IN (a,b) AND (flags & 2) <> 0)
      THEN EXISTS (
        SELECT 1 FROM application_bots app
        JOIN users bot ON bot.id=app.bot_id AND bot.deleted_at IS NULL AND bot.deactivated_at IS NULL
        JOIN developer_applications dev ON dev.id=app.application_id
        JOIN users owner ON owner.id=dev.user_id AND owner.deleted_at IS NULL AND owner.deactivated_at IS NULL
          AND owner.self_disabled_at IS NULL AND owner.deletion_at IS NULL
        JOIN guild_bots i ON i.application_id=app.application_id
        JOIN guilds g ON g.id=i.guild_id AND g.deleted_at IS NULL
        JOIN members m ON m.guild_id=i.guild_id AND m.user_id=CASE WHEN app.bot_id=a THEN b ELSE a END
        JOIN users u ON u.id=m.user_id AND (u.flags & 2)=0 AND u.deleted_at IS NULL
          AND u.deactivated_at IS NULL AND u.self_disabled_at IS NULL AND u.deletion_at IS NULL
        LEFT JOIN user_settings s ON s.user_id=m.user_id
        WHERE app.bot_id IN (a,b) AND app.token_hash IS NOT NULL
          AND NOT (COALESCE(s.fields #> '{bot_restricted_guilds,0}', '[]'::jsonb) @> jsonb_build_array(i.guild_id))
          AND NOT EXISTS (SELECT 1 FROM bans WHERE guild_id=i.guild_id AND user_id IN (a,b))
          AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocked AND
            ((user_id=a AND blocked_id=b) OR (user_id=b AND blocked_id=a)))
      ) END
    $$
    """

    execute "SELECT grant_app_role()"
  end

  def down, do: execute("DROP FUNCTION bot_dm_access(bigint,bigint)")
end
