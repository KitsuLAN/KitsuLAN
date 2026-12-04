defmodule Kitsulan.Repo.Migrations.TrackedTorrents do
  use Ecto.Migration

  @definer "SECURITY DEFINER SET search_path = public, pg_temp"

  # Трекер сообщества (Р357): чужие торренты сообщения — `.torrent`-вложения и magnet-ссылки текста —
  # строками `message_torrents`, пока сообщение живо (`Kitsulan.Messages.Torrents`). Рой (`swarm`) — хеш
  # v1 или начало хеша v2: у гибрида рой один. Строки пишет функция потока `set_message_torrents` в одной
  # транзакции с отправкой, правкой или удалением вложения (Р311: поток канала рабочая роль только
  # читает). Появилась строка — +1 на каждый её хеш анонса в очередь `tracker_ops`, ушла — −1 (триггер):
  # удаление сообщения, уборка канала, правка текста, удаление вложения — любой путь. Очередь по порядку
  # доносит до Kitsunebi `Kitsulan.Files.Releaser` (ссылки ядра `cas:track`). Выключатель инстанса
  # `torrent_tracker` — по умолчанию выключен.
  def up do
    execute """
    CREATE TABLE message_torrents (
      channel_id bigint NOT NULL,
      message_id bigint NOT NULL,
      swarm bytea NOT NULL CHECK (octet_length(swarm) = 20),
      position smallint NOT NULL,
      namespace text NOT NULL,
      info_hash bytea CHECK (octet_length(info_hash) = 20),
      info_hash_v2 bytea CHECK (octet_length(info_hash_v2) = 32),
      name text NOT NULL DEFAULT '',
      size bigint NOT NULL DEFAULT 0,
      file_count integer NOT NULL DEFAULT 0,
      attachment_blake3 bytea,
      PRIMARY KEY (channel_id, message_id, swarm),
      FOREIGN KEY (channel_id, message_id) REFERENCES messages (channel_id, id) ON DELETE CASCADE,
      CHECK (info_hash IS NOT NULL OR info_hash_v2 IS NOT NULL)
    )
    """

    execute """
    CREATE TABLE tracker_ops (
      id bigserial PRIMARY KEY,
      namespace text NOT NULL,
      info_hash bytea NOT NULL,
      swarm bytea NOT NULL,
      delta smallint NOT NULL CHECK (delta IN (-1, 1)),
      inserted_at timestamptz NOT NULL DEFAULT now()
    )
    """

    execute """
    CREATE FUNCTION message_torrents_track() RETURNS trigger LANGUAGE plpgsql AS $$
      DECLARE r message_torrents; v_delta smallint;
      BEGIN
        IF TG_OP = 'INSERT' THEN r := NEW; v_delta := 1; ELSE r := OLD; v_delta := -1; END IF;

        INSERT INTO tracker_ops (namespace, info_hash, swarm, delta, inserted_at)
        SELECT r.namespace, h.hash, r.swarm, v_delta, now()
        FROM unnest(ARRAY[r.info_hash, substring(r.info_hash_v2 FROM 1 FOR 20)]) WITH ORDINALITY AS h(hash, n)
        WHERE h.hash IS NOT NULL
        ORDER BY h.n;

        RETURN NULL;
      END $$
    """

    execute """
    CREATE TRIGGER message_torrents_track AFTER INSERT OR DELETE ON message_torrents
    FOR EACH ROW EXECUTE FUNCTION message_torrents_track()
    """

    # Торренты сообщения целиком: чего нет в `p_torrents` — уходит, новое — добавляется, оставшееся только
    # меняет место. Элемент — строковые ключи "v1", "v2" (hex), "name", "size", "files", "attachment"
    # (BLAKE3 `.torrent`-вложения, hex; нет — magnet-ссылка). `pts` и журнал двигает функция, вместе с
    # которой эта зовётся (`send_message`, `edit_message`, `remove_message_attachment`).
    execute """
    CREATE FUNCTION set_message_torrents(p_channel bigint, p_id bigint, p_namespace text, p_torrents jsonb)
      RETURNS void LANGUAGE plpgsql #{@definer}
      AS $$
      BEGIN
        DELETE FROM message_torrents t
        WHERE t.channel_id = p_channel AND t.message_id = p_id
          AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(p_torrents) x
            WHERE coalesce(decode(x->>'v1', 'hex'), substring(decode(x->>'v2', 'hex') FROM 1 FOR 20)) = t.swarm);

        INSERT INTO message_torrents AS t (channel_id, message_id, swarm, position, namespace, info_hash,
            info_hash_v2, name, size, file_count, attachment_blake3)
        SELECT p_channel, p_id,
          coalesce(decode(x.f->>'v1', 'hex'), substring(decode(x.f->>'v2', 'hex') FROM 1 FOR 20)),
          (x.n - 1)::smallint, p_namespace, decode(x.f->>'v1', 'hex'), decode(x.f->>'v2', 'hex'),
          coalesce(x.f->>'name', ''), coalesce((x.f->>'size')::bigint, 0),
          coalesce((x.f->>'files')::int, 0), decode(x.f->>'attachment', 'hex')
        FROM jsonb_array_elements(p_torrents) WITH ORDINALITY AS x(f, n)
        ON CONFLICT (channel_id, message_id, swarm) DO UPDATE SET position = EXCLUDED.position;
      END $$
    """

    # Представление перечисляет колонки на момент создания: новое собранное поле видно только в новом.
    execute "DROP VIEW message_views"
    view(:torrents)
    execute "ALTER VIEW message_views SET (security_invoker = true)"

    execute "ALTER TABLE instance_settings ADD COLUMN torrent_tracker boolean NOT NULL DEFAULT false"

    # Торренты сообщения — часть потока канала: рабочая роль их только читает.
    grant_function(", message_torrents")
    execute "SELECT grant_app_role()"
  end

  # Помощники — до `down/0`: проверка совместимых миграций (Р354) читает всё до него.
  # Как в `MessageForwards`; с торрентами — ещё собранное поле `torrents` в порядке строк.
  defp view(variant) do
    torrents =
      case variant do
        :torrents ->
          """
          ,
            coalesce((SELECT jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
                       'v1', encode(t.info_hash, 'hex'), 'v2', encode(t.info_hash_v2, 'hex'),
                       'name', t.name, 'size', t.size, 'files', t.file_count,
                       'attachment', encode(t.attachment_blake3, 'hex'))) ORDER BY t.position)
                      FROM message_torrents t
                      WHERE t.channel_id = m.channel_id AND t.message_id = m.id), '[]'::jsonb)
              AS torrents
          """

        :plain ->
          ""
      end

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
        AS attachments#{torrents}
    FROM messages m
    """
  end

  # Как в `AppRole`; `streamed` — дополнительные таблицы потока, которые рабочая роль только читает.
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
    grant_function("")
    execute "ALTER TABLE instance_settings DROP COLUMN torrent_tracker"

    execute "DROP VIEW message_views"
    view(:plain)
    execute "ALTER VIEW message_views SET (security_invoker = true)"

    execute "DROP FUNCTION set_message_torrents(bigint, bigint, text, jsonb)"
    execute "DROP TABLE message_torrents"
    execute "DROP FUNCTION message_torrents_track()"
    execute "DROP TABLE tracker_ops"
    execute "SELECT grant_app_role()"
  end
end
