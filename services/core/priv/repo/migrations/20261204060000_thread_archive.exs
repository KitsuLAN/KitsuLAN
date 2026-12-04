defmodule Kitsulan.Repo.Migrations.ThreadArchive do
  use Ecto.Migration

  @definer "SECURITY DEFINER SET search_path = public, pg_temp"

  # Ветки, шаг 2 (Р360): умолчания новых веток у канала — срок автоархива (минуты; 0 — 3 дня) и медленный
  # режим, как у Fluxer; системное сообщение «ветку переименовали» (вид 7).
  #
  # Совместимо с прежним кодом (Р354): новые колонки, ограничение шире, функция принимает больше видов.
  def up do
    execute """
    ALTER TABLE guild_channels
      ADD COLUMN default_auto_archive_minutes integer NOT NULL DEFAULT 0,
      ADD COLUMN default_thread_slowmode_ms integer NOT NULL DEFAULT 0
    """

    execute "ALTER TABLE messages DROP CONSTRAINT kind"
    execute "ALTER TABLE messages ADD CONSTRAINT kind CHECK (kind BETWEEN 0 AND 7)"
    notice_function([4, 5, 6, 7])
  end

  # Помощники — до `down/0`: проверка совместимых миграций (Р354) читает всё до него.

  # Как в `Threads`; `kinds` — виды системных сообщений веток.
  defp notice_function(kinds) do
    execute """
    CREATE OR REPLACE FUNCTION add_thread_notice(p_channel bigint, p_guild bigint, p_author bigint,
        p_candidate bigint, p_kind smallint, p_notice jsonb)
      RETURNS TABLE (message_id bigint, message_pts bigint, created_at timestamptz)
      LANGUAGE plpgsql #{@definer}
      AS $$
      DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
      BEGIN
        IF p_kind NOT IN (#{Enum.join(kinds, ", ")}) THEN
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
  end

  def down do
    notice_function([4, 5, 6])
    execute "DELETE FROM messages WHERE kind = 7"
    execute "ALTER TABLE messages DROP CONSTRAINT kind"
    execute "ALTER TABLE messages ADD CONSTRAINT kind CHECK (kind BETWEEN 0 AND 6)"

    execute """
    ALTER TABLE guild_channels
      DROP COLUMN default_auto_archive_minutes,
      DROP COLUMN default_thread_slowmode_ms
    """
  end
end
