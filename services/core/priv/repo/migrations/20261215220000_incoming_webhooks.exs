defmodule Kitsulan.Repo.Migrations.IncomingWebhooks do
  use Ecto.Migration

  def up do
    execute """
    CREATE TABLE incoming_webhooks (
      id bigint PRIMARY KEY,
      guild_id bigint NOT NULL,
      channel_id bigint NOT NULL REFERENCES guild_channels(id) ON DELETE CASCADE,
      name text NOT NULL,
      digest bytea NOT NULL UNIQUE
    )
    """

    create index(:incoming_webhooks, [:channel_id])

    execute """
    CREATE TABLE webhook_receipts (
      webhook_id bigint NOT NULL REFERENCES incoming_webhooks(id) ON DELETE CASCADE,
      request_hash bytea NOT NULL,
      payload_hash bytea NOT NULL,
      message_id bigint NOT NULL,
      inserted_at timestamptz NOT NULL DEFAULT now(),
      PRIMARY KEY (webhook_id, request_hash)
    )
    """

    create index(:webhook_receipts, [:inserted_at])
    execute "ALTER TABLE messages ADD COLUMN webhook jsonb"
    refresh_view()

    # Выдача id, запись сообщения и события потока в той же транзакции, что и ключ повтора.
    execute """
    CREATE FUNCTION post_webhook(p_channel bigint, p_candidate bigint, p_content text, p_hook bigint, p_name text)
    RETURNS TABLE (message_id bigint, message_pts bigint)
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
    DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
    BEGIN
      SELECT i.message_id, i.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) i;
      INSERT INTO messages (channel_id,id,author_id,content,nonce,mention_everyone,created_pts,kind,webhook,inserted_at)
        VALUES (p_channel,v_id,NULL,p_content,0,false,v_pts,0,jsonb_build_object('id',p_hook,'name',p_name),v_at);
      INSERT INTO channel_changes(channel_id,pts,op,message_ids,inserted_at)
        VALUES (p_channel,v_pts,1,ARRAY[v_id],v_at);
      RETURN QUERY SELECT v_id,v_pts;
    END $$
    """
  end

  def down do
    execute "DROP FUNCTION post_webhook(bigint,bigint,text,bigint,text)"
    execute "DROP VIEW message_views"
    execute "ALTER TABLE messages DROP COLUMN webhook"
    refresh_view()
    drop table(:webhook_receipts)
    drop table(:incoming_webhooks)
  end

  # Состав m.* изменился. Остальные поля как в SensitiveAttachments.
  defp refresh_view do
    execute "DROP VIEW IF EXISTS message_views"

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
                 'spoiler', a.spoiler, 'sensitive', a.sensitive, 'description', a.description, 'pinned', a.pinned,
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

    execute "SELECT grant_app_role()"
  end
end
