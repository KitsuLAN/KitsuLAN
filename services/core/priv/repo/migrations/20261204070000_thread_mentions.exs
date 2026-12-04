defmodule Kitsulan.Repo.Migrations.ThreadMentions do
  use Ecto.Migration

  @definer "SECURITY DEFINER SET search_path = public, pg_temp"

  # Ветки, шаг 3 (Р360): сообщение в ветке упомянуло роли, и участниками стали не все их люди (больше 250) —
  # отметка `thread_roles_capped`, как у Fluxer. Ставит её функция `mark_thread_roles_capped` — рабочая роль
  # строки сообщений не правит.
  #
  # Совместимо с прежним кодом (Р354): новая колонка и функция; представление пересоздано.
  def up do
    execute "ALTER TABLE messages ADD COLUMN thread_roles_capped boolean NOT NULL DEFAULT false"

    execute """
    CREATE FUNCTION mark_thread_roles_capped(p_channel bigint, p_id bigint) RETURNS void
      LANGUAGE sql #{@definer}
      AS $$ UPDATE messages SET thread_roles_capped = true WHERE channel_id = p_channel AND id = p_id $$
    """

    execute "DROP VIEW message_views"
    view()
    execute "ALTER VIEW message_views SET (security_invoker = true)"
    execute "SELECT grant_app_role()"
  end

  # Помощники — до `down/0`: проверка совместимых миграций (Р354) читает всё до него. Как в `Threads`.

  # Как в `NewsChannels`: `m.*` раскрывается в колонки при создании — с новыми колонками.
  defp view(thread \\ true) do
    thread = if thread, do: thread(), else: ""

    execute """
    CREATE VIEW message_views AS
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
                 'spoiler', a.spoiler, 'description', a.description, 'pinned', a.pinned,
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
        AS torrents#{thread}
    FROM messages m
    """
  end

  # Ветка, созданная из сообщения (тот же id, канал — её канал): сводка для `Message.thread`.
  defp thread do
    """
    ,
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
    """
  end

  def down do
    execute "DROP VIEW message_views"
    execute "DROP FUNCTION mark_thread_roles_capped(bigint, bigint)"
    execute "ALTER TABLE messages DROP COLUMN thread_roles_capped"
    view()
    execute "ALTER VIEW message_views SET (security_invoker = true)"
    execute "SELECT grant_app_role()"
  end
end
