defmodule Kitsulan.Repo.Migrations.MediaChecks do
  use Ecto.Migration

  def up do
    execute "ALTER TABLE message_attachments ADD COLUMN media_check text CHECK (media_check IN ('sensitive','unverified'))"
    refresh("'media_check', a.media_check,")
  end

  def down do
    refresh("")
    execute "ALTER TABLE message_attachments DROP COLUMN media_check"
  end

  # Сохраняем проверку в момент вставки, без права UPDATE у приложения.
  # Сигнатуры прежних функций и формат входного JSON старых клиентов совместимы.
  defp refresh(field) do
    column = if field == "", do: "", else: " media_check,"
    value = if field == "", do: "", else: " a.f->>'media_check',"

    execute """
    CREATE OR REPLACE FUNCTION send_message(
        p_channel bigint, p_guild bigint, p_author bigint, p_candidate bigint, p_content text,
        p_nonce bigint, p_reply_to bigint, p_mention_users bigint[], p_mention_roles bigint[],
        p_mention_everyone boolean, p_attachments jsonb, p_stickers jsonb, p_kind smallint,
        p_release jsonb, p_call_participants bigint[], p_notified bigint[], p_notified_read bigint[], p_forward jsonb)
      RETURNS TABLE (message_id bigint, message_pts bigint, created_at timestamptz,
                     reply_id bigint, reply_author_id bigint, reply_content text,
                     reply_has_file boolean, notified bigint[], notified_last_read bigint[],
                     notified_mentions int[])
      LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
      AS $$
      DECLARE
        v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
        r_id bigint; r_author bigint; r_content text; r_file boolean;
        v_notified bigint[]; v_reads bigint[]; v_mentions int[];
      BEGIN
        IF p_reply_to IS NOT NULL AND p_reply_to <> 0 THEN
          SELECT m.id, m.author_id, coalesce(nullif(m.content, ''), m.forward->>'content', ''), m.has_file INTO r_id, r_author, r_content, r_file
          FROM messages m WHERE m.channel_id = p_channel AND m.id = p_reply_to;
        END IF;

        SELECT i.message_id, i.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) i;

        INSERT INTO messages (channel_id, id, author_id, content, nonce, reply_to_id, mention_everyone,
            created_pts, stickers, kind, release, call_participant_ids, has_file, has_image, has_video,
            has_sound, inserted_at, forward)
        VALUES (p_channel, v_id, p_author, p_content, p_nonce, r_id, p_mention_everyone, v_pts, p_stickers,
          p_kind, p_release, p_call_participants, jsonb_array_length(p_attachments) > 0,
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "image/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "video/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "audio/")'), v_at, p_forward);

        INSERT INTO message_user_mentions (channel_id, message_id, user_id)
        SELECT p_channel, v_id, u FROM unnest(p_mention_users) u;

        INSERT INTO message_role_mentions (channel_id, message_id, role_id)
        SELECT p_channel, v_id, r FROM unnest(p_mention_roles) r;

        INSERT INTO message_attachments (channel_id, message_id, position, author_id, guild_id, namespace,
            blake3, name, size, mime, width, height, thumbnail, thumbhash, spoiler, sensitive,#{column} description,
            held_until, pinned, outside_quota)
        SELECT p_channel, v_id, (a.n - 1)::smallint, p_author, p_guild, a.f->>'ns',
          decode(a.f->>'blake3', 'hex'), coalesce(a.f->>'name', 'file'), (a.f->>'size')::bigint,
          coalesce(a.f->>'mime', ''), coalesce((a.f->>'width')::int, 0),
          coalesce((a.f->>'height')::int, 0),
          CASE WHEN coalesce(a.f->>'thumbnail', '') <> '' THEN decode(a.f->>'thumbnail', 'hex') END,
          coalesce(a.f->>'thumbhash', ''), coalesce((a.f->>'spoiler')::boolean, false), coalesce((a.f->>'sensitive')::boolean, false),#{value}
          coalesce(a.f->>'description', ''), to_timestamp((a.f->>'node_until')::bigint),
          coalesce((a.f->>'pinned')::boolean, false), coalesce((a.f->>'outside_quota')::boolean, false)
        FROM jsonb_array_elements(p_attachments) WITH ORDINALITY AS a(f, n);

        INSERT INTO channel_changes (channel_id, pts, op, message_ids, inserted_at)
        VALUES (p_channel, v_pts, 1, ARRAY[v_id], v_at);

        INSERT INTO read_states AS r (user_id, guild_id, channel_id, last_read_message_id, mention_count)
        VALUES (p_author, p_guild, p_channel, v_id, 0)
        ON CONFLICT (user_id, channel_id) DO UPDATE
          SET last_read_message_id = GREATEST(r.last_read_message_id, EXCLUDED.last_read_message_id),
              mention_count = 0;

        WITH counted AS (
          INSERT INTO read_states AS r (user_id, guild_id, channel_id, last_read_message_id, mention_count)
          SELECT t.u, p_guild, p_channel, t.lr, 1
          FROM unnest(p_notified, p_notified_read) AS t(u, lr)
          WHERE NOT EXISTS (SELECT 1 FROM blocks b
                            WHERE b.user_id = t.u AND b.blocked_id = p_author AND b.blocked)
          ON CONFLICT (user_id, channel_id) DO UPDATE SET mention_count = r.mention_count + 1
          RETURNING r.user_id, r.last_read_message_id, r.mention_count
        )
        SELECT coalesce(array_agg(c.user_id ORDER BY c.user_id), '{}'),
               coalesce(array_agg(c.last_read_message_id ORDER BY c.user_id), '{}'),
               coalesce(array_agg(c.mention_count ORDER BY c.user_id), '{}')
        INTO v_notified, v_reads, v_mentions FROM counted c;

        RETURN QUERY SELECT v_id, v_pts, v_at, r_id, r_author, r_content, r_file, v_notified, v_reads,
          v_mentions;
      END $$
    """

    execute """
    CREATE OR REPLACE FUNCTION deliver_crosspost(p_channel bigint, p_guild bigint, p_candidate bigint, p_content text,
        p_attachments jsonb, p_stickers jsonb, p_embeds jsonb, p_crosspost jsonb, p_follow bigint,
        p_source_channel bigint, p_source_message bigint)
      RETURNS TABLE (message_id bigint, message_pts bigint, created_at timestamptz)
      LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
      DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
      BEGIN
        SELECT i.message_id, i.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) i;

        INSERT INTO messages (channel_id, id, author_id, content, nonce, mention_everyone, created_pts,
            stickers, embeds, kind, crosspost, has_file, has_image, has_video, has_sound, inserted_at)
        VALUES (p_channel, v_id, NULL, p_content, 0, false, v_pts, p_stickers, p_embeds, 0, p_crosspost,
          jsonb_array_length(p_attachments) > 0,
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "image/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "video/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "audio/")'), v_at);

        INSERT INTO message_attachments (channel_id, message_id, position, author_id, guild_id, namespace,
            blake3, name, size, mime, width, height, thumbnail, thumbhash, spoiler, sensitive,#{column} description,
            held_until, pinned, outside_quota)
        SELECT p_channel, v_id, (a.n - 1)::smallint, NULL, p_guild, a.f->>'ns',
          decode(a.f->>'blake3', 'hex'), coalesce(a.f->>'name', 'file'), (a.f->>'size')::bigint,
          coalesce(a.f->>'mime', ''), coalesce((a.f->>'width')::int, 0),
          coalesce((a.f->>'height')::int, 0),
          CASE WHEN coalesce(a.f->>'thumbnail', '') <> '' THEN decode(a.f->>'thumbnail', 'hex') END,
          coalesce(a.f->>'thumbhash', ''), coalesce((a.f->>'spoiler')::boolean, false), coalesce((a.f->>'sensitive')::boolean, false),#{value}
          coalesce(a.f->>'description', ''), to_timestamp((a.f->>'node_until')::bigint),
          coalesce((a.f->>'pinned')::boolean, false), coalesce((a.f->>'outside_quota')::boolean, false)
        FROM jsonb_array_elements(p_attachments) WITH ORDINALITY AS a(f, n);

        INSERT INTO channel_changes (channel_id, pts, op, message_ids, inserted_at)
        VALUES (p_channel, v_pts, 1, ARRAY[v_id], v_at);

        INSERT INTO crossposts (channel_id, message_id, guild_id, follow_id, source_channel_id, source_message_id)
        VALUES (p_channel, v_id, p_guild, p_follow, p_source_channel, p_source_message);

        RETURN QUERY SELECT v_id, v_pts, v_at;
      END $$
    """

    execute """
    CREATE OR REPLACE FUNCTION post_webhook(p_channel bigint, p_candidate bigint, p_content text, p_hook bigint, p_name text, p_guild bigint, p_attachments jsonb, p_embeds jsonb)
    RETURNS TABLE (message_id bigint, message_pts bigint)
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
    BEGIN
      SELECT i.message_id, i.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) i;
      INSERT INTO messages (channel_id,id,author_id,content,nonce,mention_everyone,created_pts,kind,webhook,embeds,has_file,has_image,has_video,has_sound,inserted_at)
        VALUES (p_channel,v_id,NULL,p_content,0,false,v_pts,0,jsonb_build_object('id',p_hook,'name',p_name),p_embeds,
          jsonb_array_length(p_attachments) > 0,
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "image/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "video/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "audio/")'), v_at);

        INSERT INTO message_attachments (channel_id, message_id, position, author_id, guild_id, namespace,
            blake3, name, size, mime, width, height, thumbnail, thumbhash, spoiler, sensitive,#{column} description,
            held_until, pinned, outside_quota)
        SELECT p_channel, v_id, (a.n - 1)::smallint, NULL, p_guild, a.f->>'ns',
          decode(a.f->>'blake3', 'hex'), coalesce(a.f->>'name', 'file'), (a.f->>'size')::bigint,
          coalesce(a.f->>'mime', ''), coalesce((a.f->>'width')::int, 0),
          coalesce((a.f->>'height')::int, 0),
          CASE WHEN coalesce(a.f->>'thumbnail', '') <> '' THEN decode(a.f->>'thumbnail', 'hex') END,
          coalesce(a.f->>'thumbhash', ''), coalesce((a.f->>'spoiler')::boolean, false), coalesce((a.f->>'sensitive')::boolean, false),#{value}
          coalesce(a.f->>'description', ''), to_timestamp((a.f->>'node_until')::bigint),
          coalesce((a.f->>'pinned')::boolean, false), coalesce((a.f->>'outside_quota')::boolean, false)
        FROM jsonb_array_elements(p_attachments) WITH ORDINALITY AS a(f, n);
      INSERT INTO channel_changes(channel_id,pts,op,message_ids,inserted_at)
        VALUES (p_channel,v_pts,1,ARRAY[v_id],v_at);
      RETURN QUERY SELECT v_id,v_pts;
    END $$
    """

    execute """
    CREATE OR REPLACE VIEW message_views WITH (security_invoker = true) AS
    SELECT m.*,
      ARRAY(SELECT u.user_id FROM message_user_mentions u
            WHERE u.channel_id = m.channel_id AND u.message_id = m.id ORDER BY u.user_id)
        AS mention_user_ids,
      ARRAY(SELECT r.role_id FROM message_role_mentions r
            WHERE r.channel_id = m.channel_id AND r.message_id = m.id ORDER BY r.role_id)
        AS mention_role_ids,
      ARRAY(SELECT c.emoji FROM message_reaction_counts c
            WHERE c.channel_id = m.channel_id AND c.message_id = m.id ORDER BY c.first_at, c.emoji)
        AS reaction_emojis,
      ARRAY(SELECT c.count FROM message_reaction_counts c
            WHERE c.channel_id = m.channel_id AND c.message_id = m.id ORDER BY c.first_at, c.emoji)
        AS reaction_counts,
      coalesce((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                 'ns', a.namespace, 'blake3', encode(a.blake3, 'hex'), 'name', a.name,
                 'size', a.size, 'mime', a.mime, 'width', a.width, 'height', a.height,
                 'thumbnail', coalesce(encode(a.thumbnail, 'hex'), ''), 'thumbhash', a.thumbhash,
                 'spoiler', a.spoiler, 'sensitive', a.sensitive, #{field} 'description', a.description, 'pinned', a.pinned,
                 'node_until', extract(epoch FROM a.held_until)::bigint,
                 'outside_quota', a.outside_quota)) ORDER BY a.position)
                FROM message_attachments a
                WHERE a.channel_id = m.channel_id AND a.message_id = m.id), '[]'::jsonb)
        AS attachments,
      coalesce((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                 'v1', encode(t.info_hash, 'hex'), 'v2', encode(t.info_hash_v2, 'hex'),
                 'name', t.name, 'size', t.size, 'files', t.file_count,
                 'attachment', encode(t.attachment_blake3, 'hex'))) ORDER BY t.position)
                FROM message_torrents t
                WHERE t.channel_id = m.channel_id AND t.message_id = m.id), '[]'::jsonb)
        AS torrents,
      (SELECT jsonb_build_object(
                'guild_id', t.guild_id, 'parent_id', t.parent_id, 'kind', t.kind,
                'owner_id', coalesce(t.owner_id, 0), 'name', t.name, 'archived', t.archived,
                'locked', t.locked, 'invitable', t.invitable, 'auto_archive_minutes', t.auto_archive_minutes,
                'archived_at', (extract(epoch FROM t.archived_at) * 1000)::bigint,
                'created_at', (extract(epoch FROM t.inserted_at) * 1000)::bigint,
                'slowmode_ms', t.slowmode_ms, 'message_count', t.message_count,
                'total_message_sent', t.total_message_sent,
                'member_count', (SELECT count(*) FROM thread_members tm WHERE tm.thread_id = t.id),
                'last_message_id', coalesce((SELECT s.last_message_id FROM channel_states s
                                             WHERE s.channel_id = t.id), 0))
       FROM threads t
       WHERE t.id = m.id AND t.parent_id = m.channel_id AND t.deleted_at IS NULL) AS thread
    FROM messages m
    """
  end
end
