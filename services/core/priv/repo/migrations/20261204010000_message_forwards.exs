defmodule Kitsulan.Repo.Migrations.MessageForwards do
  use Ecto.Migration

  @definer "SECURITY DEFINER SET search_path = public, pg_temp"

  @old_send "send_message(bigint, bigint, bigint, bigint, text, bigint, bigint, bigint[], bigint[], boolean, jsonb, jsonb, smallint, jsonb, bigint[], bigint[], bigint[])"
  @new_send "send_message(bigint, bigint, bigint, bigint, text, bigint, bigint, bigint[], bigint[], boolean, jsonb, jsonb, smallint, jsonb, bigint[], bigint[], bigint[], jsonb)"

  # Пересылка (Р351): снимок пересланного сообщения — `messages.forward` (`Kitsulan.Messages.Forward`),
  # NULL — не пересылка. Файлы снимка — обычные вложения пересылки (`message_attachments`): копии в
  # неймспейсе её канала, ссылки снимает тот же триггер. Картинки превью снимка — в его `embeds`: их
  # ссылки снимают удаление и уборка канала, как у превью самого сообщения. Текст снимка — в поиске.
  def up do
    execute "ALTER TABLE messages ADD COLUMN forward jsonb"

    # Представление перечисляет колонки `messages` на момент создания: новую колонку видно только в
    # новом. Права рабочей роли на него — снова функцией (`grant_app_role`, Р314).
    execute "DROP VIEW message_views"
    view(:up)
    execute "ALTER VIEW message_views SET (security_invoker = true)"

    execute "DROP FUNCTION #{@old_send}"
    send_message(:forward)
    execute "ALTER FUNCTION #{@new_send} #{@definer}"

    release_functions(:forward)

    # Текст для поиска — и текст снимка. Выражение индекса — по функции: новая функция, новый индекс.
    execute "DROP INDEX messages_search"
    execute "DROP FUNCTION messages_search_text(text, jsonb)"

    execute """
    CREATE FUNCTION messages_search_text(content text, release jsonb, forward jsonb) RETURNS text
      LANGUAGE sql IMMUTABLE PARALLEL SAFE
      AS $$ SELECT content || coalesce(' ' || (release->>'name') || ' ' || (release->>'version') ||
                   ' ' || coalesce(release->>'notes', ''), '') ||
                   coalesce(' ' || (forward->>'content'), '') $$
    """

    search_index("messages_search_text(content, release, forward)")
    execute "SELECT grant_app_role()"
  end

  def down do
    execute "DROP INDEX messages_search"
    execute "DROP FUNCTION messages_search_text(text, jsonb, jsonb)"

    execute """
    CREATE FUNCTION messages_search_text(content text, release jsonb) RETURNS text
      LANGUAGE sql IMMUTABLE PARALLEL SAFE
      AS $$ SELECT content || coalesce(' ' || (release->>'name') || ' ' || (release->>'version') ||
                   ' ' || coalesce(release->>'notes', ''), '') $$
    """

    search_index("messages_search_text(content, release)")

    release_functions(:plain)

    execute "DROP FUNCTION #{@new_send}"
    send_message(:plain)
    execute "ALTER FUNCTION #{@old_send} #{@definer}"

    execute "DROP VIEW message_views"
    execute "ALTER TABLE messages DROP COLUMN forward"
    view(:down)
    execute "ALTER VIEW message_views SET (security_invoker = true)"
    execute "SELECT grant_app_role()"
  end

  # Как в `MessageViews`: `m.*` раскрывается в колонки при создании.
  defp view(_direction) do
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
        AS attachments
    FROM messages m
    """
  end

  defp search_index(text) do
    execute """
    CREATE INDEX messages_search ON messages USING paradedb (
      id, channel_id, author_id, mention_everyone, is_pinned,
      has_file, has_image, has_video, has_sound, has_sticker, has_embed, has_link,
      (#{text}::pdb.simple('alias=search_ru', 'stemmer=russian')),
      (#{text}::pdb.simple('alias=search_en', 'stemmer=english'))
    )
    """
  end

  # Новое сообщение — как в `ChannelStreamFunctions`; с пересылкой — ещё `p_forward` (снимок или NULL),
  # а превью ответа на пересылку — текст её снимка.
  defp send_message(variant) do
    {forward_param, forward_column, forward_value, reply_content} =
      case variant do
        :forward ->
          {", p_forward jsonb", ", forward", ", p_forward",
           "coalesce(nullif(m.content, ''), m.forward->>'content', '')"}

        :plain ->
          {"", "", "", "m.content"}
      end

    execute """
    CREATE FUNCTION send_message(
        p_channel bigint, p_guild bigint, p_author bigint, p_candidate bigint, p_content text,
        p_nonce bigint, p_reply_to bigint, p_mention_users bigint[], p_mention_roles bigint[],
        p_mention_everyone boolean, p_attachments jsonb, p_stickers jsonb, p_kind smallint,
        p_release jsonb, p_call_participants bigint[], p_notified bigint[], p_notified_read bigint[]#{forward_param})
      RETURNS TABLE (message_id bigint, message_pts bigint, created_at timestamptz,
                     reply_id bigint, reply_author_id bigint, reply_content text,
                     reply_has_file boolean, notified bigint[], notified_last_read bigint[],
                     notified_mentions int[])
      LANGUAGE plpgsql
      AS $$
      DECLARE
        v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
        r_id bigint; r_author bigint; r_content text; r_file boolean;
        v_notified bigint[]; v_reads bigint[]; v_mentions int[];
      BEGIN
        IF p_reply_to IS NOT NULL AND p_reply_to <> 0 THEN
          SELECT m.id, m.author_id, #{reply_content}, m.has_file INTO r_id, r_author, r_content, r_file
          FROM messages m WHERE m.channel_id = p_channel AND m.id = p_reply_to;
        END IF;

        SELECT i.message_id, i.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) i;

        INSERT INTO messages (channel_id, id, author_id, content, nonce, reply_to_id, mention_everyone,
            created_pts, stickers, kind, release, call_participant_ids, has_file, has_image, has_video,
            has_sound, inserted_at#{forward_column})
        VALUES (p_channel, v_id, p_author, p_content, p_nonce, r_id, p_mention_everyone, v_pts, p_stickers,
          p_kind, p_release, p_call_participants, jsonb_array_length(p_attachments) > 0,
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "image/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "video/")'),
          jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "audio/")'), v_at#{forward_value});

        INSERT INTO message_user_mentions (channel_id, message_id, user_id)
        SELECT p_channel, v_id, u FROM unnest(p_mention_users) u;

        INSERT INTO message_role_mentions (channel_id, message_id, role_id)
        SELECT p_channel, v_id, r FROM unnest(p_mention_roles) r;

        INSERT INTO message_attachments (channel_id, message_id, position, author_id, guild_id, namespace,
            blake3, name, size, mime, width, height, thumbnail, thumbhash, spoiler, description,
            held_until, pinned, outside_quota)
        SELECT p_channel, v_id, (a.n - 1)::smallint, p_author, p_guild, a.f->>'ns',
          decode(a.f->>'blake3', 'hex'), coalesce(a.f->>'name', 'file'), (a.f->>'size')::bigint,
          coalesce(a.f->>'mime', ''), coalesce((a.f->>'width')::int, 0),
          coalesce((a.f->>'height')::int, 0),
          CASE WHEN coalesce(a.f->>'thumbnail', '') <> '' THEN decode(a.f->>'thumbnail', 'hex') END,
          coalesce(a.f->>'thumbhash', ''), coalesce((a.f->>'spoiler')::boolean, false),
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
  end

  # Удаление пачки и уборка стёртого канала — как в `ChannelStreamFunctions` и `AppRole`; с пересылкой
  # в очередь снятия идут и картинки превью её снимка. Сообщение с несколькими превью даёт несколько строк
  # соединения: id и счёт — по разным сообщениям (раньше id повторялись).
  defp release_functions(variant) do
    embeds =
      case variant do
        :forward -> "m.embeds || coalesce(m.forward->'embeds', '[]'::jsonb)"
        :plain -> "m.embeds"
      end

    execute """
    CREATE OR REPLACE FUNCTION delete_messages(p_channel bigint, p_ids bigint[])
      RETURNS TABLE (message_pts bigint, deleted bigint[])
      LANGUAGE plpgsql #{@definer}
      AS $$
      DECLARE v_ids bigint[]; v_embeds jsonb; v_pts bigint;
      BEGIN
        WITH gone AS (
          DELETE FROM messages m WHERE m.channel_id = p_channel AND m.id = ANY(p_ids)
          RETURNING m.id, #{embeds} AS embeds
        )
        SELECT coalesce(array_agg(DISTINCT g.id ORDER BY g.id), '{}'),
               coalesce(jsonb_agg(e) FILTER (WHERE e IS NOT NULL), '[]')
        INTO v_ids, v_embeds
        FROM gone g LEFT JOIN LATERAL jsonb_array_elements(g.embeds) e ON true;

        PERFORM release_embed_images(v_embeds);

        UPDATE channel_states s
        SET pts = s.pts + 1,
            last_message_id = coalesce((SELECT max(m.id) FROM messages m WHERE m.channel_id = p_channel), 0)
        WHERE s.channel_id = p_channel
        RETURNING s.pts INTO v_pts;

        INSERT INTO channel_changes (channel_id, pts, op, message_ids, inserted_at)
        VALUES (p_channel, v_pts, 2, v_ids, now());

        RETURN QUERY SELECT v_pts, v_ids;
      END $$
    """

    execute """
    CREATE OR REPLACE FUNCTION purge_channel_messages(p_channel bigint, p_batch int)
      RETURNS int LANGUAGE plpgsql #{@definer} AS $$
      DECLARE v_count int; v_embeds jsonb;
      BEGIN
        WITH gone AS (
          DELETE FROM messages m
          WHERE m.channel_id = p_channel
            AND m.id IN (SELECT x.id FROM messages x WHERE x.channel_id = p_channel LIMIT p_batch)
          RETURNING m.id, #{embeds} AS embeds
        )
        SELECT count(DISTINCT g.id), coalesce(jsonb_agg(e) FILTER (WHERE e IS NOT NULL), '[]')
        INTO v_count, v_embeds
        FROM gone g LEFT JOIN LATERAL jsonb_array_elements(g.embeds) e ON true;

        PERFORM release_embed_images(v_embeds);
        RETURN v_count;
      END $$
    """
  end
end
