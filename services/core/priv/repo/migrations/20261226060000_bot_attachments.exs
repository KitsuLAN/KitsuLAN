defmodule Kitsulan.Repo.Migrations.BotAttachments do
  use Ecto.Migration

  def up do
    execute """
    CREATE FUNCTION set_bot_files(p_channel bigint,p_message bigint,p_author bigint,p_guild bigint,p_keep smallint[],p_attachments jsonb)
    RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    DECLARE old_position smallint; next_position smallint := 0;
    BEGIN
      PERFORM 1 FROM messages m
        JOIN application_bots b ON b.bot_id=m.author_id
        JOIN guild_bots i ON i.application_id=b.application_id AND i.guild_id=p_guild
        JOIN roles r ON r.bot_id=b.bot_id AND r.guild_id=p_guild
        LEFT JOIN threads t ON t.id=p_channel AND t.guild_id=p_guild
        JOIN guild_channels c ON c.id=coalesce(t.parent_id,p_channel) AND c.guild_id=p_guild
        WHERE m.channel_id=p_channel AND m.id=p_message AND m.author_id=p_author
          AND b.token_hash IS NOT NULL AND m.kind=0 AND c.deleted_at IS NULL
          AND ((t.id IS NULL AND c.kind IN (1,5)) OR
               (t.kind IN (1,3) AND t.deleted_at IS NULL AND NOT t.archived AND NOT t.locked AND c.kind IN (1,5,6,7)))
        FOR UPDATE OF m FOR SHARE OF b,i;
      IF NOT FOUND THEN RAISE EXCEPTION 'bot message unavailable'; END IF;

      -- Снимаем ссылки только для исключённых файлов. Остальные сдвигаем в исходном порядке.
      DELETE FROM message_attachments WHERE channel_id=p_channel AND message_id=p_message AND NOT (position=ANY(p_keep));
      FOR old_position IN SELECT position FROM message_attachments
          WHERE channel_id=p_channel AND message_id=p_message ORDER BY position LOOP
        UPDATE message_attachments SET position=next_position WHERE channel_id=p_channel AND message_id=p_message AND position=old_position;
        next_position := next_position+1;
      END LOOP;
        INSERT INTO message_attachments (channel_id, message_id, position, author_id, guild_id, namespace,
            blake3, name, size, mime, width, height, thumbnail, thumbhash, spoiler, sensitive, media_check, description,
            held_until, pinned, outside_quota)
        SELECT p_channel, p_message, (next_position + a.n - 1)::smallint, p_author, p_guild, a.f->>'ns',
          decode(a.f->>'blake3', 'hex'), coalesce(a.f->>'name', 'file'), (a.f->>'size')::bigint,
          coalesce(a.f->>'mime', ''), coalesce((a.f->>'width')::int, 0),
          coalesce((a.f->>'height')::int, 0),
          CASE WHEN coalesce(a.f->>'thumbnail', '') <> '' THEN decode(a.f->>'thumbnail', 'hex') END,
          coalesce(a.f->>'thumbhash', ''), coalesce((a.f->>'spoiler')::boolean, false), coalesce((a.f->>'sensitive')::boolean, false), a.f->>'media_check',
          coalesce(a.f->>'description', ''), to_timestamp((a.f->>'node_until')::bigint),
          coalesce((a.f->>'pinned')::boolean, false), coalesce((a.f->>'outside_quota')::boolean, false)
        FROM jsonb_array_elements(p_attachments) WITH ORDINALITY AS a(f, n);

      UPDATE messages SET (has_file,has_image,has_video,has_sound) = (
        SELECT count(*)>0,coalesce(bool_or(mime LIKE 'image/%'),false),
          coalesce(bool_or(mime LIKE 'video/%'),false),coalesce(bool_or(mime LIKE 'audio/%'),false)
        FROM message_attachments WHERE channel_id=p_channel AND message_id=p_message
      ) WHERE channel_id=p_channel AND id=p_message;
    END $$
    """

    execute "SELECT grant_app_role()"
  end

  def down do
    execute "DROP FUNCTION set_bot_files(bigint,bigint,bigint,bigint,smallint[],jsonb)"
  end
end
