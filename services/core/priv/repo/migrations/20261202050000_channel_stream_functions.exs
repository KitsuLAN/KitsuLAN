defmodule Kitsulan.Repo.Migrations.ChannelStreamFunctions do
  use Ecto.Migration

  # Записи потока канала — функциями Postgres (Р311, шаг 4; `docs/REVIEW_db_postgres.md` § 3): одна запись —
  # один вызов, транзакция и блокировки головы потока живут внутри него. Права, решения и события — в ядре
  # (процесс сообщества знает роли, упоминания, медленный режим); здесь — инварианты хранения.
  def change do
    # Новое сообщение (`Kitsulan.Messages.Store.send!/3`): ответ — есть ли такое сообщение в канале; id и
    # pts от головы потока (`channel_issue_message_id`, Р313); строка, упоминания, вложения по порядку и
    # признаки поиска по ним; журнал; прочитанное автора; +1 упоминание оповещённым — кроме заблокировавших
    # автора (Р49), строки нет — с отсчётом от вступления (`p_notified_read`). Вложения — сведения о файлах
    # (`Kitsulan.Files`) списком `jsonb`, как их читает `message_views`. Ответ — id, pts, время, превью
    # ответа и кому упоминание засчитано.
    execute(
      """
      CREATE FUNCTION send_message(
          p_channel bigint, p_guild bigint, p_author bigint, p_candidate bigint, p_content text,
          p_nonce bigint, p_reply_to bigint, p_mention_users bigint[], p_mention_roles bigint[],
          p_mention_everyone boolean, p_attachments jsonb, p_stickers jsonb, p_kind smallint,
          p_release jsonb, p_call_participants bigint[], p_notified bigint[], p_notified_read bigint[])
        RETURNS TABLE (message_id bigint, message_pts bigint, created_at timestamptz,
                       reply_id bigint, reply_author_id bigint, reply_content text,
                       reply_has_file boolean, notified bigint[])
        LANGUAGE plpgsql
        AS $$
        DECLARE
          v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
          r_id bigint; r_author bigint; r_content text; r_file boolean;
          v_notified bigint[];
        BEGIN
          IF p_reply_to IS NOT NULL AND p_reply_to <> 0 THEN
            SELECT m.id, m.author_id, m.content, m.has_file INTO r_id, r_author, r_content, r_file
            FROM messages m WHERE m.channel_id = p_channel AND m.id = p_reply_to;
          END IF;

          SELECT i.message_id, i.message_pts INTO v_id, v_pts
          FROM channel_issue_message_id(p_channel, p_candidate) i;

          INSERT INTO messages (channel_id, id, author_id, content, nonce, reply_to_id, mention_everyone,
              created_pts, stickers, kind, release, call_participant_ids, has_file, has_image, has_video,
              has_sound, inserted_at)
          VALUES (p_channel, v_id, p_author, p_content, p_nonce, r_id, p_mention_everyone, v_pts, p_stickers,
            p_kind, p_release, p_call_participants, jsonb_array_length(p_attachments) > 0,
            jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "image/")'),
            jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "video/")'),
            jsonb_path_exists(p_attachments, '$[*] ? (@.mime starts with "audio/")'), v_at);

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
            RETURNING r.user_id
          )
          SELECT coalesce(array_agg(c.user_id), '{}') INTO v_notified FROM counted c;

          RETURN QUERY SELECT v_id, v_pts, v_at, r_id, r_author, r_content, r_file, v_notified;
        END $$
      """,
      "DROP FUNCTION send_message(bigint, bigint, bigint, bigint, text, bigint, bigint, bigint[], bigint[], boolean, jsonb, jsonb, smallint, jsonb, bigint[], bigint[], bigint[])"
    )

    # Файл вложения больше не нужен сообщению — ссылка на него в очередь снятия (Р205): удаление
    # сообщения, уборка канала, любой путь, который убирает строку вложения. Закреплённый (Ш6г) —
    # с закрепом: его снимают до ссылки.
    execute(
      """
      CREATE FUNCTION message_attachments_release() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        INSERT INTO file_releases (namespace, blake3, pinned, inserted_at)
        VALUES (OLD.namespace, OLD.blake3, OLD.pinned, now());
        RETURN NULL;
      END $$
      """,
      "DROP FUNCTION message_attachments_release()"
    )

    execute(
      """
      CREATE TRIGGER message_attachments_release AFTER DELETE ON message_attachments
      FOR EACH ROW EXECUTE FUNCTION message_attachments_release()
      """,
      "DROP TRIGGER message_attachments_release ON message_attachments"
    )

    # Картинки превью ссылок (Ш6в) — в очередь снятия: их сведения — как у вложения ("ns", "blake3").
    execute(
      """
      CREATE FUNCTION release_embed_images(p_embeds jsonb) RETURNS void LANGUAGE sql AS $$
        INSERT INTO file_releases (namespace, blake3, pinned, inserted_at)
        SELECT e->'image'->>'ns', decode(e->'image'->>'blake3', 'hex'), false, now()
        FROM jsonb_array_elements(p_embeds) e
        WHERE jsonb_typeof(e->'image') = 'object'
      $$
      """,
      "DROP FUNCTION release_embed_images(jsonb)"
    )

    # Правка (`Kitsulan.Messages.Store.update!/4`): прежний текст — в версии, если текст изменился
    # (Р42; до 100 версий, Р48); строка; упоминания — если ядро передало новые (NULL — те же); превью
    # ссылок — оставшиеся, картинки ушедших — в очередь снятия; pts и журнал. Ответ — pts и время правки.
    execute(
      """
      CREATE FUNCTION edit_message(
          p_channel bigint, p_id bigint, p_content text, p_issued_at timestamptz, p_embeds jsonb,
          p_dropped_embeds jsonb, p_revision_id bigint, p_mention_users bigint[], p_mention_roles bigint[],
          p_mention_everyone boolean)
        RETURNS TABLE (message_pts bigint, edited_at timestamptz)
        LANGUAGE plpgsql
        AS $$
        DECLARE v_old text; v_since timestamptz; v_at timestamptz := clock_timestamp(); v_pts bigint;
        BEGIN
          SELECT m.content, coalesce(m.edited_at, m.inserted_at) INTO v_old, v_since
          FROM messages m WHERE m.channel_id = p_channel AND m.id = p_id;

          IF v_old IS DISTINCT FROM p_content THEN
            INSERT INTO message_revisions (id, channel_id, message_id, content, created_at)
            VALUES (p_revision_id, p_channel, p_id, v_old, v_since);

            DELETE FROM message_revisions r
            WHERE r.channel_id = p_channel AND r.message_id = p_id
              AND r.id NOT IN (SELECT x.id FROM message_revisions x
                               WHERE x.channel_id = p_channel AND x.message_id = p_id
                               ORDER BY x.created_at DESC, x.id DESC LIMIT 100);
          END IF;

          UPDATE messages m
          SET content = p_content, edited_at = v_at, edit_issued_at = p_issued_at, embeds = p_embeds,
              mention_everyone = coalesce(p_mention_everyone, m.mention_everyone)
          WHERE m.channel_id = p_channel AND m.id = p_id;

          IF p_mention_users IS NOT NULL THEN
            DELETE FROM message_user_mentions u WHERE u.channel_id = p_channel AND u.message_id = p_id;
            INSERT INTO message_user_mentions (channel_id, message_id, user_id)
            SELECT p_channel, p_id, u FROM unnest(p_mention_users) u;
          END IF;

          IF p_mention_roles IS NOT NULL THEN
            DELETE FROM message_role_mentions r WHERE r.channel_id = p_channel AND r.message_id = p_id;
            INSERT INTO message_role_mentions (channel_id, message_id, role_id)
            SELECT p_channel, p_id, r FROM unnest(p_mention_roles) r;
          END IF;

          PERFORM release_embed_images(p_dropped_embeds);

          UPDATE channel_states s SET pts = s.pts + 1 WHERE s.channel_id = p_channel RETURNING s.pts INTO v_pts;
          INSERT INTO channel_changes (channel_id, pts, op, message_ids, inserted_at)
          VALUES (p_channel, v_pts, 1, ARRAY[p_id], v_at);

          RETURN QUERY SELECT v_pts, v_at;
        END $$
      """,
      "DROP FUNCTION edit_message(bigint, bigint, text, timestamptz, jsonb, jsonb, bigint, bigint[], bigint[], boolean)"
    )

    # Удаление пачки (`Kitsulan.Messages.Store.delete!/2`): строки — с версиями, упоминаниями, реакциями
    # и вложениями каскадом (файлы вложений — в очередь триггером), картинки превью — в очередь; последнее
    # сообщение канала, pts, надгробие. Ответ — pts и какие сообщения удалены.
    execute(
      """
      CREATE FUNCTION delete_messages(p_channel bigint, p_ids bigint[])
        RETURNS TABLE (message_pts bigint, deleted bigint[])
        LANGUAGE plpgsql
        AS $$
        DECLARE v_ids bigint[]; v_embeds jsonb; v_pts bigint;
        BEGIN
          WITH gone AS (
            DELETE FROM messages m WHERE m.channel_id = p_channel AND m.id = ANY(p_ids)
            RETURNING m.id, m.embeds
          )
          SELECT coalesce(array_agg(g.id ORDER BY g.id), '{}'),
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
      """,
      "DROP FUNCTION delete_messages(bigint, bigint[])"
    )
  end
end
