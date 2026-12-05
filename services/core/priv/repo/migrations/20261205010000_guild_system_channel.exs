defmodule Kitsulan.Repo.Migrations.GuildSystemChannel do
  use Ecto.Migration

  @definer "SECURITY DEFINER SET search_path = public, pg_temp"

  # Настройки сообщества, шаг 1 (паритет 2.3, Р364): системный канал и «не сообщать о входе», AFK-канал и время до
  # переноса (60–3600 с, как у Fluxer), «скрыть корону владельца»; системное сообщение «участник вошёл» (вид 8).
  # Каналы — без внешнего ключа: каналы удаляются мягко, ссылки сообщества снимает команда удаления канала (как у
  # инвайтов). Системного канала у прежних сообществ нет — внезапных сообщений о входе не будет (Р364).
  #
  # Совместимо с прежним кодом (Р354): новые колонки с умолчаниями, ограничение шире, новая функция.
  def up do
    execute """
    ALTER TABLE guilds
      ADD COLUMN system_channel_id bigint,
      ADD COLUMN suppress_join_notices boolean NOT NULL DEFAULT false,
      ADD COLUMN afk_channel_id bigint,
      ADD COLUMN afk_timeout_s integer NOT NULL DEFAULT 300 CONSTRAINT afk_timeout_s CHECK (afk_timeout_s BETWEEN 60 AND 3600),
      ADD COLUMN hide_owner_crown boolean NOT NULL DEFAULT false
    """

    execute "ALTER TABLE messages DROP CONSTRAINT kind"
    execute "ALTER TABLE messages ADD CONSTRAINT kind CHECK (kind BETWEEN 0 AND 8)"

    # Как `add_thread_notice` (Р360), без подробностей: автор — вошедший, ему — прочитано.
    execute """
    CREATE FUNCTION add_join_notice(p_channel bigint, p_guild bigint, p_author bigint, p_candidate bigint)
      RETURNS TABLE (message_id bigint, message_pts bigint, created_at timestamptz)
      LANGUAGE plpgsql #{@definer}
      AS $$
      DECLARE v_id bigint; v_pts bigint; v_at timestamptz := clock_timestamp();
      BEGIN
        SELECT i.message_id, i.message_pts INTO v_id, v_pts
        FROM channel_issue_message_id(p_channel, p_candidate) i;

        INSERT INTO messages (channel_id, id, author_id, content, nonce, mention_everyone, created_pts, kind,
            inserted_at)
        VALUES (p_channel, v_id, p_author, '', 0, false, v_pts, 8, v_at);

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
    execute "DROP FUNCTION add_join_notice(bigint, bigint, bigint, bigint)"
    execute "DELETE FROM messages WHERE kind = 8"
    execute "ALTER TABLE messages DROP CONSTRAINT kind"
    execute "ALTER TABLE messages ADD CONSTRAINT kind CHECK (kind BETWEEN 0 AND 7)"

    execute """
    ALTER TABLE guilds
      DROP COLUMN system_channel_id,
      DROP COLUMN suppress_join_notices,
      DROP COLUMN afk_channel_id,
      DROP COLUMN afk_timeout_s,
      DROP COLUMN hide_owner_crown
    """
  end
end
