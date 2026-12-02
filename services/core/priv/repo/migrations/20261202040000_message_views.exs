defmodule Kitsulan.Repo.Migrations.MessageViews do
  use Ecto.Migration

  # Сообщение для чтения (Р311): строка `messages` и её дочерние строки — упоминания, сводка реакций —
  # одним запросом. Схема ядра `Message` читает это представление; массивы собирают подзапросы по
  # ключу, только для отданных строк. Писать в представление можно в столбцы самой строки (Postgres
  # делает такие представления изменяемыми сам) — так ядро пишет, пока записи не стали функциями.
  def change do
    execute(
      """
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
          AS reaction_counts
      FROM messages m
      """,
      "DROP VIEW message_views"
    )
  end
end
