defmodule Kitsulan.Repo.Migrations.ForumPosts do
  use Ecto.Migration

  def up do
    execute """
    ALTER TABLE threads
      ADD COLUMN applied_tags bigint[] NOT NULL DEFAULT '{}',
      ADD COLUMN pinned boolean NOT NULL DEFAULT false,
      ADD CONSTRAINT post_tags_limit CHECK (cardinality(applied_tags) <= 5)
    """

    execute "CREATE UNIQUE INDEX one_pinned_post ON threads(parent_id) WHERE pinned AND NOT archived AND deleted_at IS NULL"

    execute counts(true)
  end

  def down do
    execute counts(false)
    execute "DROP INDEX one_pinned_post"
    execute "ALTER TABLE threads DROP COLUMN applied_tags, DROP COLUMN pinned"
  end

  # Сохраняем триггер и сигнатуру Р360 для работающих экземпляров ядра.
  # Сообщение с id самого поста не является ответом и не меняет счётчики.
  defp counts(posts?) do
    """
    CREATE OR REPLACE FUNCTION messages_thread_count() RETURNS trigger LANGUAGE plpgsql
    SECURITY DEFINER SET search_path = public, pg_temp AS $$
    BEGIN
      IF TG_OP = 'INSERT' THEN
        UPDATE threads SET message_count = message_count + 1, total_message_sent = total_message_sent + 1
        WHERE id = NEW.channel_id #{if posts?, do: "AND NEW.id <> NEW.channel_id", else: ""};
      ELSE
        UPDATE threads SET message_count = greatest(message_count - 1, 0)
        WHERE id = OLD.channel_id #{if posts?, do: "AND OLD.id <> OLD.channel_id", else: ""};
      END IF;
      RETURN NULL;
    END $$
    """
  end
end
