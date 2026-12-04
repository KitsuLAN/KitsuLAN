defmodule Kitsulan.Repo.Migrations.Threads do
  use Ecto.Migration

  @definer "SECURITY DEFINER SET search_path = public, pg_temp"

  # Ветки (Р360, `Kitsulan.Threads`). Ветка — свой поток (`channels`, вид 3), в структуру сообщества не входит.
  #
  # - `threads` — ветка: канал (`parent_id`), вид (1 — публичная, 2 — приватная, 3 — ветка новостей), создатель,
  #   имя, архив и блокировка, срок автоархива, медленный режим, создана ли из сообщения (тогда id — id того
  #   сообщения), счётчики сообщений. Мягкое удаление — `deleted_at`, сообщения стирает уборка; канал или
  #   сообщество удалены — ветки уходят с ними.
  # - `thread_members` — участники: когда вступил, писал ли, уведомления ветки. Ушёл из сообщества — ушёл и из
  #   веток (внешний ключ на участие).
  # - Счётчики сообщений ветки ведёт триггер на `messages`: любой путь записи и удаления.
  # - Системные сообщения веток (виды 4–6: создана, участник добавлен, убран) пишет `add_thread_notice`.
  # - Права веток (биты 31–33: создавать публичные, приватные, писать в ветках) — как у Fluxer: @everyone и
  #   переопределения каналов, где есть «Отправлять сообщения» (бит 9), получают их там же.
  #
  # Совместимо с прежним кодом (Р354): новые таблицы, колонка, функции; ограничения шире; лишние биты прав
  # прежний код отбрасывает (`Permissions.known/1`); представление пересоздано.
  def up do
    execute "ALTER TABLE channels DROP CONSTRAINT kind"
    execute "ALTER TABLE channels ADD CONSTRAINT kind CHECK (kind IN (1, 2, 3))"
    execute "ALTER TABLE messages DROP CONSTRAINT kind"
    execute "ALTER TABLE messages ADD CONSTRAINT kind CHECK (kind BETWEEN 0 AND 6)"
    execute "ALTER TABLE messages ADD COLUMN thread_notice jsonb"

    execute """
    CREATE TABLE threads (
      id bigint PRIMARY KEY REFERENCES channels (id) ON DELETE CASCADE,
      guild_id bigint NOT NULL REFERENCES guilds (id) ON DELETE CASCADE,
      parent_id bigint NOT NULL REFERENCES guild_channels (id) ON DELETE CASCADE,
      kind smallint NOT NULL CONSTRAINT kind CHECK (kind IN (1, 2, 3)),
      owner_id bigint REFERENCES users (id) ON DELETE SET NULL,
      name text NOT NULL,
      archived boolean NOT NULL DEFAULT false,
      locked boolean NOT NULL DEFAULT false,
      invitable boolean NOT NULL DEFAULT true,
      auto_archive_minutes integer NOT NULL DEFAULT 4320,
      archived_at timestamptz NOT NULL,
      slowmode_ms integer NOT NULL DEFAULT 0,
      from_message boolean NOT NULL DEFAULT false,
      message_count integer NOT NULL DEFAULT 0,
      total_message_sent integer NOT NULL DEFAULT 0,
      deleted_at timestamptz,
      inserted_at timestamptz NOT NULL DEFAULT now()
    )
    """

    execute "CREATE INDEX threads_active ON threads (guild_id) WHERE NOT archived AND deleted_at IS NULL"

    execute """
    CREATE INDEX threads_archived ON threads (parent_id, archived_at DESC, id DESC)
      WHERE archived AND deleted_at IS NULL
    """

    execute "CREATE INDEX threads_deleted ON threads (deleted_at) WHERE deleted_at IS NOT NULL"

    execute """
    CREATE TABLE thread_members (
      thread_id bigint NOT NULL REFERENCES threads (id) ON DELETE CASCADE,
      user_id bigint NOT NULL,
      guild_id bigint NOT NULL,
      joined_at timestamptz NOT NULL DEFAULT now(),
      interacted boolean NOT NULL DEFAULT false,
      notify smallint NOT NULL DEFAULT 0 CONSTRAINT notify CHECK (notify BETWEEN 0 AND 3),
      muted boolean NOT NULL DEFAULT false,
      muted_until timestamptz,
      PRIMARY KEY (thread_id, user_id),
      FOREIGN KEY (guild_id, user_id) REFERENCES members (guild_id, user_id) ON DELETE CASCADE
    )
    """

    execute "CREATE INDEX thread_members_user ON thread_members (guild_id, user_id)"

    # Счётчики: сообщений сейчас и отправлено за всё время — у ветки; у остальных потоков строки нет.
    execute """
    CREATE FUNCTION messages_thread_count() RETURNS trigger LANGUAGE plpgsql #{@definer} AS $$
    BEGIN
      IF TG_OP = 'INSERT' THEN
        UPDATE threads SET message_count = message_count + 1, total_message_sent = total_message_sent + 1
        WHERE id = NEW.channel_id;
      ELSE
        UPDATE threads SET message_count = greatest(message_count - 1, 0) WHERE id = OLD.channel_id;
      END IF;
      RETURN NULL;
    END $$
    """

    execute """
    CREATE TRIGGER messages_thread_count AFTER INSERT OR DELETE ON messages
      FOR EACH ROW EXECUTE FUNCTION messages_thread_count()
    """

    # Системное сообщение веток: как `add_follow_message` — автору прочитано.
    execute """
    CREATE FUNCTION add_thread_notice(p_channel bigint, p_guild bigint, p_author bigint, p_candidate bigint,
        p_kind smallint, p_notice jsonb)
      RETURNS TABLE (message_id bigint, message_pts bigint, created_at timestamptz)
      LANGUAGE plpgsql #{@definer}
      AS $$
      DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
      BEGIN
        IF p_kind NOT IN (4, 5, 6) THEN
          RAISE EXCEPTION 'not a thread notice: %', p_kind;
        END IF;

        SELECT i.message_id, i.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) i;

        INSERT INTO messages (channel_id, id, author_id, content, nonce, mention_everyone, created_pts, kind,
            thread_notice, inserted_at)
        VALUES (p_channel, v_id, p_author, '', 0, false, v_pts, p_kind, p_notice, v_at);

        INSERT INTO channel_changes (channel_id, pts, op, message_ids, inserted_at)
        VALUES (p_channel, v_pts, 1, ARRAY[v_id], v_at);

        INSERT INTO read_states AS r (user_id, guild_id, channel_id, last_read_message_id, mention_count)
        VALUES (p_author, p_guild, p_channel, v_id, 0)
        ON CONFLICT (user_id, channel_id) DO UPDATE
          SET last_read_message_id = GREATEST(r.last_read_message_id, EXCLUDED.last_read_message_id);

        RETURN QUERY SELECT v_id, v_pts, v_at;
      END $$
    """

    # Права веток там, где можно писать (как засев Fluxer): @everyone и переопределения.
    execute """
    UPDATE roles SET permissions = permissions | #{thread_bits()}
    WHERE id = guild_id AND permissions & #{send_bit()} <> 0
    """

    execute """
    UPDATE permission_overwrites SET allow = allow | #{thread_bits()} WHERE allow & #{send_bit()} <> 0
    """

    execute """
    UPDATE permission_overwrites SET deny = deny | #{thread_bits()} WHERE deny & #{send_bit()} <> 0
    """

    execute "DROP VIEW message_views"
    view()
    execute "ALTER VIEW message_views SET (security_invoker = true)"
    execute "SELECT grant_app_role()"
  end

  # Помощники — до `down/0`: проверка совместимых миграций (Р354) читает всё до него.

  # Биты `create_public_threads`, `create_private_threads`, `send_messages_in_threads` и
  # `send_messages`; `manage_threads` (30) засев не выдаёт.
  defp thread_bits, do: Bitwise.bsl(1, 31) + Bitwise.bsl(1, 32) + Bitwise.bsl(1, 33)
  defp send_bit, do: Bitwise.bsl(1, 9)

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
    execute "DROP FUNCTION add_thread_notice(bigint, bigint, bigint, bigint, smallint, jsonb)"
    execute "DROP TRIGGER messages_thread_count ON messages"
    execute "DROP FUNCTION messages_thread_count()"

    # Потоки веток с сообщениями, прочитанным и журналом — каскадом от строки потока.
    execute "DELETE FROM channels WHERE kind = 3"
    execute "DROP TABLE thread_members"
    execute "DROP TABLE threads"

    execute "DELETE FROM messages WHERE kind BETWEEN 4 AND 6"
    execute "ALTER TABLE messages DROP COLUMN thread_notice"
    execute "ALTER TABLE messages DROP CONSTRAINT kind"
    execute "ALTER TABLE messages ADD CONSTRAINT kind CHECK (kind IN (0, 1, 2, 3))"
    execute "ALTER TABLE channels DROP CONSTRAINT kind"
    execute "ALTER TABLE channels ADD CONSTRAINT kind CHECK (kind IN (1, 2))"

    mask = Bitwise.bsl(1, 30) + thread_bits()

    execute "UPDATE roles SET permissions = permissions & ~#{mask} WHERE permissions & #{mask} <> 0"

    execute "UPDATE permission_overwrites SET allow = allow & ~#{mask}, deny = deny & ~#{mask}"

    view(false)
    execute "ALTER VIEW message_views SET (security_invoker = true)"
    execute "SELECT grant_app_role()"
  end
end
