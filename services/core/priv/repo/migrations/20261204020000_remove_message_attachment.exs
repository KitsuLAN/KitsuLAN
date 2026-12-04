defmodule Kitsulan.Repo.Migrations.RemoveMessageAttachment do
  use Ecto.Migration

  # Убрать вложение из сообщения (Р352, `Kitsulan.Messages.Store.remove_attachment!/2`) — функцией потока
  # канала (Р311, шаг 4), от владельца, как остальные записи потока: строка вложения уходит (ссылка на
  # файл — в очередь снятия триггером `message_attachments_release`), вложения за ней сдвигаются на её
  # место, признаки поиска по вложениям пересчитываются, сообщение — изменено (`edited_at`; отметку
  # офлайн-правки текста `edit_issued_at` не трогает), pts и журнал. Ответ — pts и время правки.
  def up do
    execute """
    CREATE FUNCTION remove_message_attachment(p_channel bigint, p_id bigint, p_position smallint)
      RETURNS TABLE (message_pts bigint, edited_at timestamptz)
      LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
      AS $$
      DECLARE v_at timestamptz := clock_timestamp(); v_pts bigint;
      BEGIN
        DELETE FROM message_attachments a
        WHERE a.channel_id = p_channel AND a.message_id = p_id AND a.position = p_position;

        -- Сдвиг в два шага: номер — часть ключа, по одному на месте он столкнулся бы с соседом.
        UPDATE message_attachments a SET position = -a.position
        WHERE a.channel_id = p_channel AND a.message_id = p_id AND a.position > p_position;

        UPDATE message_attachments a SET position = -a.position - 1
        WHERE a.channel_id = p_channel AND a.message_id = p_id AND a.position < 0;

        UPDATE messages m
        SET edited_at = v_at,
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
  end

  def down do
    execute "DROP FUNCTION remove_message_attachment(bigint, bigint, smallint)"
  end
end
