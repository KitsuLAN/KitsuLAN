defmodule Kitsulan.Repo.Migrations.MessageSearch do
  use Ecto.Migration

  # Поиск по сообщениям (Д12, Р156, Р309): слова — полнотекстовым поиском Postgres с конфигурацией
  # `russian` (кириллица — русским стеммером, латиница — английским), середина слова, имена и адреса —
  # триграммами `pg_trgm` (расширение из поставки Postgres). У версии релиза ищутся и название, версия,
  # заметки. Колонка вычисляемая: правка текста пересчитывает её сама.
  def up do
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

  def down do
    execute "DROP INDEX messages_content_trgm"
    execute "DROP INDEX messages_search"
    execute "ALTER TABLE messages DROP COLUMN search"
  end
end
