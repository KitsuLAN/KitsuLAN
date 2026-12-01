-- Таблица — как messages ядра в части поиска; имя — из переменной :t.
CREATE TABLE :t (
  channel_id bigint NOT NULL,
  id bigint NOT NULL,
  author_id bigint,
  content text NOT NULL,
  attachments jsonb[] NOT NULL DEFAULT ARRAY[]::jsonb[],
  search tsvector GENERATED ALWAYS AS (to_tsvector('russian'::regconfig, content)) STORED,
  PRIMARY KEY (channel_id, id)
);
