defmodule Kitsulan.Repo.Migrations.NewsChannels do
  use Ecto.Migration

  @definer "SECURITY DEFINER SET search_path = public, pg_temp"

  # Новостные каналы (Р359, `Kitsulan.News`). Вид канала «Новости» (5) и вид сообщения «канал подписан» (3).
  #
  # - `channel_follows` — подписки: текстовый канал-получатель (`channel_id`) на новостной (`source_channel_id`),
  #   кто подписал. Канал удалён — подписки уходят (мягкое удаление снимает их само, уборка — внешним ключом).
  # - Публикация (`publish_message`) отмечает сообщение (`published_at`) и ставит в очередь `crosspost_ops`
  #   доставку каждому подписчику (1). Копию пишет функция `deliver_crosspost` в потоке канала-получателя:
  #   автора нет, `crosspost` — источник, связь «исходное → копия» — `crossposts` (копию удалили — связь
  #   ушла). Правка опубликованного (текст, превью, правка, убранный файл) — синхронизация копий (2), удаление
  #   — пометка «исходное удалено» (3): триггеры на `messages`, любой путь. Копию меняет `sync_crosspost`.
  #   Очередь по порядку доносит `Kitsulan.News.Delivery` у лидера кластера.
  # - Системное сообщение о подписке пишет `add_follow_message`.
  # - У вложения копии автора нет: `message_attachments.author_id` — без NOT NULL, квота — сообщества.
  #
  # Совместимо с прежним кодом (Р354): новые колонки, таблицы и функции, ограничения шире, представление
  # пересоздано.
  def up do
    execute "ALTER TABLE guild_channels DROP CONSTRAINT kind"
    execute "ALTER TABLE guild_channels ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 5)"
    execute "ALTER TABLE messages DROP CONSTRAINT kind"
    execute "ALTER TABLE messages ADD CONSTRAINT kind CHECK (kind IN (0, 1, 2, 3))"

    execute """
    ALTER TABLE messages
      ADD COLUMN published_at timestamptz,
      ADD COLUMN crosspost jsonb,
      ADD COLUMN follow jsonb
    """

    execute "ALTER TABLE message_attachments ALTER COLUMN author_id DROP NOT NULL"

    execute """
    CREATE TABLE channel_follows (
      id bigint PRIMARY KEY,
      source_guild_id bigint NOT NULL,
      source_channel_id bigint NOT NULL REFERENCES guild_channels (id) ON DELETE CASCADE,
      guild_id bigint NOT NULL,
      channel_id bigint NOT NULL REFERENCES guild_channels (id) ON DELETE CASCADE,
      creator_id bigint REFERENCES users (id) ON DELETE SET NULL,
      inserted_at timestamptz NOT NULL DEFAULT now(),
      UNIQUE (channel_id, source_channel_id)
    )
    """

    execute "CREATE INDEX channel_follows_source ON channel_follows (source_channel_id)"

    execute """
    CREATE TABLE crossposts (
      channel_id bigint NOT NULL,
      message_id bigint NOT NULL,
      guild_id bigint NOT NULL,
      follow_id bigint NOT NULL,
      source_channel_id bigint NOT NULL,
      source_message_id bigint NOT NULL,
      PRIMARY KEY (channel_id, message_id),
      FOREIGN KEY (channel_id, message_id) REFERENCES messages (channel_id, id) ON DELETE CASCADE
    )
    """

    execute "CREATE INDEX crossposts_source ON crossposts (source_channel_id, source_message_id)"

    execute """
    CREATE UNIQUE INDEX crossposts_once ON crossposts (source_channel_id, source_message_id, follow_id)
    """

    execute """
    CREATE TABLE crosspost_ops (
      id bigserial PRIMARY KEY,
      op smallint NOT NULL CHECK (op IN (1, 2, 3)),
      source_channel_id bigint NOT NULL,
      source_message_id bigint NOT NULL,
      follow_id bigint,
      channel_id bigint,
      message_id bigint,
      inserted_at timestamptz NOT NULL DEFAULT now()
    )
    """

    # Опубликованное изменилось или удалено — копиям синхронизация (2) или пометка (3).
    execute """
    CREATE FUNCTION messages_crosspost_changed() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF TG_OP = 'DELETE' THEN
          INSERT INTO crosspost_ops (op, source_channel_id, source_message_id, follow_id, channel_id, message_id)
          SELECT 3, c.source_channel_id, c.source_message_id, c.follow_id, c.channel_id, c.message_id
          FROM crossposts c WHERE c.source_channel_id = OLD.channel_id AND c.source_message_id = OLD.id;
        ELSE
          INSERT INTO crosspost_ops (op, source_channel_id, source_message_id, follow_id, channel_id, message_id)
          SELECT 2, c.source_channel_id, c.source_message_id, c.follow_id, c.channel_id, c.message_id
          FROM crossposts c WHERE c.source_channel_id = NEW.channel_id AND c.source_message_id = NEW.id;
        END IF;
        RETURN NULL;
      END $$
    """

    execute """
    CREATE TRIGGER messages_crosspost_sync AFTER UPDATE ON messages FOR EACH ROW
    WHEN (OLD.published_at IS NOT NULL AND (OLD.content IS DISTINCT FROM NEW.content
          OR OLD.embeds IS DISTINCT FROM NEW.embeds OR OLD.embeds_suppressed IS DISTINCT FROM NEW.embeds_suppressed
          OR OLD.edited_at IS DISTINCT FROM NEW.edited_at))
    EXECUTE FUNCTION messages_crosspost_changed()
    """

    execute """
    CREATE TRIGGER messages_crosspost_gone AFTER DELETE ON messages FOR EACH ROW
    WHEN (OLD.published_at IS NOT NULL)
    EXECUTE FUNCTION messages_crosspost_changed()
    """

    # Опубликовать: отметка, pts и журнал, доставка подписчикам. Ответ — pts; уже опубликовано — 0.
    execute """
    CREATE FUNCTION publish_message(p_channel bigint, p_id bigint) RETURNS bigint
      LANGUAGE plpgsql #{@definer} AS $$
      DECLARE v_pts bigint;
      BEGIN
        UPDATE messages m SET published_at = clock_timestamp()
        WHERE m.channel_id = p_channel AND m.id = p_id AND m.published_at IS NULL;
        IF NOT FOUND THEN RETURN 0; END IF;

        v_pts := touch_message(p_channel, p_id);

        INSERT INTO crosspost_ops (op, source_channel_id, source_message_id, follow_id, channel_id)
        SELECT 1, p_channel, p_id, f.id, f.channel_id FROM channel_follows f
        WHERE f.source_channel_id = p_channel ORDER BY f.id;

        RETURN v_pts;
      END $$
    """

    # Копия публикации в канале-получателе — как отправка (`send_message`), но без автора, упоминаний и
    # прочитанного; превью — сразу, источник — в `crosspost`, связь — в `crossposts`.
    execute """
    CREATE FUNCTION deliver_crosspost(p_channel bigint, p_guild bigint, p_candidate bigint, p_content text,
        p_attachments jsonb, p_stickers jsonb, p_embeds jsonb, p_crosspost jsonb, p_follow bigint,
        p_source_channel bigint, p_source_message bigint)
      RETURNS TABLE (message_id bigint, message_pts bigint, created_at timestamptz)
      LANGUAGE plpgsql #{@definer} AS $$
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
            blake3, name, size, mime, width, height, thumbnail, thumbhash, spoiler, description,
            held_until, pinned, outside_quota)
        SELECT p_channel, v_id, (a.n - 1)::smallint, NULL, p_guild, a.f->>'ns',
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

        INSERT INTO crossposts (channel_id, message_id, guild_id, follow_id, source_channel_id, source_message_id)
        VALUES (p_channel, v_id, p_guild, p_follow, p_source_channel, p_source_message);

        RETURN QUERY SELECT v_id, v_pts, v_at;
      END $$
    """

    # Копия вслед за исходным: текст, превью (картинки ушедших — в очередь снятия), источник; вложения на
    # местах `p_remove` уходят (ссылки — триггером), остальные сдвигаются. Копии нет — пустой ответ.
    execute """
    CREATE FUNCTION sync_crosspost(p_channel bigint, p_id bigint, p_content text, p_embeds jsonb,
        p_crosspost jsonb, p_remove smallint[])
      RETURNS TABLE (message_pts bigint, edited_at timestamptz)
      LANGUAGE plpgsql #{@definer} AS $$
      DECLARE v_at timestamptz := clock_timestamp(); v_pts bigint; v_old jsonb;
      BEGIN
        SELECT m.embeds INTO v_old FROM messages m
        WHERE m.channel_id = p_channel AND m.id = p_id FOR UPDATE;
        IF NOT FOUND THEN RETURN; END IF;

        PERFORM release_embed_images(coalesce(
          (SELECT jsonb_agg(e) FROM jsonb_array_elements(v_old) e
           WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p_embeds) n WHERE n = e)), '[]'::jsonb));

        DELETE FROM message_attachments a
        WHERE a.channel_id = p_channel AND a.message_id = p_id AND a.position = ANY(p_remove);

        -- Сдвиг в два шага: номер — часть ключа.
        UPDATE message_attachments a SET position = (-1 - r.n)::smallint
        FROM (SELECT x.position, row_number() OVER (ORDER BY x.position) - 1 AS n
              FROM message_attachments x WHERE x.channel_id = p_channel AND x.message_id = p_id) r
        WHERE a.channel_id = p_channel AND a.message_id = p_id AND a.position = r.position;

        UPDATE message_attachments a SET position = -a.position - 1
        WHERE a.channel_id = p_channel AND a.message_id = p_id AND a.position < 0;

        UPDATE messages m
        SET content = p_content, embeds = p_embeds, crosspost = p_crosspost, edited_at = v_at,
            has_file = EXISTS (SELECT 1 FROM message_attachments a
                               WHERE a.channel_id = p_channel AND a.message_id = p_id),
            has_image = EXISTS (SELECT 1 FROM message_attachments a
                                WHERE a.channel_id = p_channel AND a.message_id = p_id
                                  AND a.mime LIKE 'image/%'),
            has_video = EXISTS (SELECT 1 FROM message_attachments a
                                WHERE a.channel_id = p_channel AND a.message_id = p_id
                                  AND a.mime LIKE 'video/%'),
            has_sound = EXISTS (SELECT 1 FROM message_attachments a
                                WHERE a.channel_id = p_channel AND a.message_id = p_id
                                  AND a.mime LIKE 'audio/%')
        WHERE m.channel_id = p_channel AND m.id = p_id;

        UPDATE channel_states s SET pts = s.pts + 1 WHERE s.channel_id = p_channel RETURNING s.pts INTO v_pts;
        INSERT INTO channel_changes (channel_id, pts, op, message_ids, inserted_at)
        VALUES (p_channel, v_pts, 1, ARRAY[p_id], v_at);

        RETURN QUERY SELECT v_pts, v_at;
      END $$
    """

    # «Канал подписан на новости»: автор — кто подписал, на что — в `follow`; автору — прочитано.
    execute """
    CREATE FUNCTION add_follow_message(p_channel bigint, p_guild bigint, p_author bigint, p_candidate bigint,
        p_follow jsonb)
      RETURNS TABLE (message_id bigint, message_pts bigint, created_at timestamptz)
      LANGUAGE plpgsql #{@definer} AS $$
      DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
      BEGIN
        SELECT i.message_id, i.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) i;

        INSERT INTO messages (channel_id, id, author_id, content, nonce, mention_everyone, created_pts, kind,
            follow, inserted_at)
        VALUES (p_channel, v_id, p_author, '', 0, false, v_pts, 3, p_follow, v_at);

        INSERT INTO channel_changes (channel_id, pts, op, message_ids, inserted_at)
        VALUES (p_channel, v_pts, 1, ARRAY[v_id], v_at);

        INSERT INTO read_states AS r (user_id, guild_id, channel_id, last_read_message_id, mention_count)
        VALUES (p_author, p_guild, p_channel, v_id, 0)
        ON CONFLICT (user_id, channel_id) DO UPDATE
          SET last_read_message_id = GREATEST(r.last_read_message_id, EXCLUDED.last_read_message_id);

        RETURN QUERY SELECT v_id, v_pts, v_at;
      END $$
    """

    execute "DROP VIEW message_views"
    view()
    execute "ALTER VIEW message_views SET (security_invoker = true)"

    # Связь «исходное → копия» — часть потока канала: рабочая роль её только читает.
    grant_function(", message_torrents, crossposts")
    execute "SELECT grant_app_role()"
  end

  # Помощники — до `down/0`: проверка совместимых миграций (Р354) читает всё до него.

  # Как в `TrackedTorrents`: `m.*` раскрывается в колонки при создании — с новыми колонками.
  defp view do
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
        AS torrents
    FROM messages m
    """
  end

  # Как в `AppRole` и `TrackedTorrents`; `streamed` — таблицы потока сверх исходных, рабочая роль их только
  # читает.
  defp grant_function(streamed) do
    execute """
    CREATE OR REPLACE FUNCTION grant_app_role() RETURNS text LANGUAGE plpgsql AS $$
    DECLARE app text := current_user || '_app';
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = app) THEN
        RETURN NULL;
      END IF;

      EXECUTE format('GRANT USAGE ON SCHEMA public TO %I', app);
      EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO %I', app);
      EXECUTE format('GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO %I', app);
      EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA public
                      GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO %I', app);
      EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE, SELECT ON SEQUENCES TO %I', app);

      -- Поток канала — только функциями.
      EXECUTE format('REVOKE INSERT, UPDATE, DELETE ON messages, message_views, message_user_mentions,
                      message_role_mentions, message_reactions, message_reaction_counts, message_attachments,
                      message_revisions, channel_states, channel_changes, read_states#{streamed} FROM %I', app);
      EXECUTE format('REVOKE ALL ON snowflake_fallback FROM %I', app);

      -- Правки на месте, не трогающие поток (pts и журнал — `touch_message`).
      EXECUTE format('GRANT UPDATE (embeds, embeds_suppressed, call_participant_ids, call_ended_at, release)
                      ON messages, message_views TO %I', app);
      EXECUTE format('GRANT UPDATE (spoiler, description, pinned, held_until) ON message_attachments TO %I', app);

      -- Аудит — только добавление и чтение.
      EXECUTE format('REVOKE UPDATE, DELETE ON audit_log FROM %I', app);

      RETURN app;
    END $$
    """
  end

  def down do
    grant_function(", message_torrents")
    execute "DROP VIEW message_views"

    for function <- [
          "add_follow_message(bigint, bigint, bigint, bigint, jsonb)",
          "sync_crosspost(bigint, bigint, text, jsonb, jsonb, smallint[])",
          "deliver_crosspost(bigint, bigint, bigint, text, jsonb, jsonb, jsonb, jsonb, bigint, bigint, bigint)",
          "publish_message(bigint, bigint)"
        ],
        do: execute("DROP FUNCTION #{function}")

    execute "DROP TRIGGER messages_crosspost_gone ON messages"
    execute "DROP TRIGGER messages_crosspost_sync ON messages"
    execute "DROP FUNCTION messages_crosspost_changed()"
    execute "DROP TABLE crosspost_ops"
    execute "DROP TABLE crossposts"
    execute "DROP TABLE channel_follows"

    # Копии без автора и сообщения о подписке прежней схеме не по силам.
    execute "DELETE FROM messages WHERE crosspost IS NOT NULL OR kind = 3"
    execute "ALTER TABLE message_attachments ALTER COLUMN author_id SET NOT NULL"

    execute "ALTER TABLE messages DROP COLUMN published_at, DROP COLUMN crosspost, DROP COLUMN follow"

    execute "ALTER TABLE messages DROP CONSTRAINT kind"
    execute "ALTER TABLE messages ADD CONSTRAINT kind CHECK (kind IN (0, 1, 2))"
    execute "UPDATE guild_channels SET kind = 1 WHERE kind = 5"
    execute "ALTER TABLE guild_channels DROP CONSTRAINT kind"
    execute "ALTER TABLE guild_channels ADD CONSTRAINT kind CHECK (kind BETWEEN 1 AND 4)"

    view()
    execute "ALTER VIEW message_views SET (security_invoker = true)"
    execute "SELECT grant_app_role()"
  end
end
