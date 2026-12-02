defmodule Kitsulan.Repo.Migrations.MessageSearchPgSearch do
  use Ecto.Migration

  # Поиск по сообщениям на pg_search (Р310, `docs/REVIEW_search_engines.md`): индекс BM25 (Tantivy внутри
  # Postgres) отдаёт первые N по времени или совпадению сам и фильтрует каналы, авторов, упоминания и
  # признаки у себя. GIN по `tsvector` и триграммы Р309 уходят.
  #
  # Текст для поиска — сообщение и, у версии релиза, название, версия, заметки: функция, а не колонка, —
  # копии текста в таблице нет. Индексируется дважды: русским и английским стеммером. Признаки `has:` и
  # закреп — колонки, по ним фильтрует индекс: из строки сообщения — вычисляемые, по вложениям (они в
  # своей таблице, Р311) — ставит ядро при отправке: вложения сообщения потом не меняются.
  def up do
    execute "CREATE EXTENSION IF NOT EXISTS pg_search CASCADE"

    execute "DROP INDEX messages_content_trgm"
    execute "DROP INDEX messages_search"
    execute "ALTER TABLE messages DROP COLUMN search"
    execute "DROP EXTENSION pg_trgm"

    execute """
    CREATE FUNCTION messages_search_text(content text, release jsonb) RETURNS text
      LANGUAGE sql IMMUTABLE PARALLEL SAFE
      AS $$ SELECT content || coalesce(' ' || (release->>'name') || ' ' || (release->>'version') ||
                   ' ' || coalesce(release->>'notes', ''), '') $$
    """

    execute """
    ALTER TABLE messages
      ADD COLUMN is_pinned boolean GENERATED ALWAYS AS (pinned_at IS NOT NULL) STORED,
      ADD COLUMN has_file boolean NOT NULL DEFAULT false,
      ADD COLUMN has_image boolean NOT NULL DEFAULT false,
      ADD COLUMN has_video boolean NOT NULL DEFAULT false,
      ADD COLUMN has_sound boolean NOT NULL DEFAULT false,
      ADD COLUMN has_sticker boolean GENERATED ALWAYS AS (jsonb_array_length(stickers) > 0) STORED,
      ADD COLUMN has_embed boolean GENERATED ALWAYS AS (jsonb_array_length(embeds) > 0) STORED,
      ADD COLUMN has_link boolean GENERATED ALWAYS AS (content ~* 'https?://') STORED
    """

    execute """
    CREATE INDEX messages_search ON messages USING paradedb (
      id, channel_id, author_id, mention_everyone, is_pinned,
      has_file, has_image, has_video, has_sound, has_sticker, has_embed, has_link,
      (messages_search_text(content, release)::pdb.simple('alias=search_ru', 'stemmer=russian')),
      (messages_search_text(content, release)::pdb.simple('alias=search_en', 'stemmer=english'))
    )
    """
  end

  def down do
    execute "DROP INDEX messages_search"

    execute """
    ALTER TABLE messages
      DROP COLUMN is_pinned, DROP COLUMN has_file, DROP COLUMN has_image, DROP COLUMN has_video,
      DROP COLUMN has_sound, DROP COLUMN has_sticker, DROP COLUMN has_embed, DROP COLUMN has_link
    """

    execute "DROP FUNCTION messages_search_text(text, jsonb)"
    execute "DROP EXTENSION pg_search"
    execute "CREATE EXTENSION IF NOT EXISTS pg_trgm"

    execute """
    ALTER TABLE messages ADD COLUMN search tsvector GENERATED ALWAYS AS (
      to_tsvector('russian'::regconfig,
        content || ' ' || coalesce(release->>'name', '') || ' ' ||
        coalesce(release->>'version', '') || ' ' || coalesce(release->>'notes', ''))
    ) STORED
    """

    execute "CREATE INDEX messages_search ON messages USING gin (search)"
    execute "CREATE INDEX messages_content_trgm ON messages USING gin (content gin_trgm_ops)"
  end
end
