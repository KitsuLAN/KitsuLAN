-- Таблицы итогов и функция замера (один раз на базу).
CREATE TABLE IF NOT EXISTS results (
  dataset text, engine text, label text, scope text,
  median_ms numeric, max_ms numeric, rows int, plan text, at timestamptz DEFAULT now()
);
CREATE TABLE IF NOT EXISTS builds (dataset text, engine text, what text, value numeric, unit text);

-- Семь прогонов EXPLAIN ANALYZE (TIMING OFF), в счёт — со второго: планирование + исполнение.
CREATE OR REPLACE FUNCTION bench(ds text, engine text, label text, scope text, q text) RETURNS void AS $$
DECLARE
  j jsonb;
  t numeric[] := '{}';
  p text;
BEGIN
  FOR i IN 1..7 LOOP
    BEGIN
      EXECUTE 'EXPLAIN (ANALYZE, TIMING OFF, FORMAT JSON) ' || q INTO j;
    EXCEPTION WHEN query_canceled THEN
      INSERT INTO results VALUES (ds, engine, label, scope, -1, -1, NULL, 'timeout');
      RETURN;
    END;
    IF i > 1 THEN
      t := t || ((j->0->>'Planning Time')::numeric + (j->0->>'Execution Time')::numeric);
    END IF;
  END LOOP;
  SELECT string_agg(DISTINCT x #>> '{}', ',') INTO p FROM jsonb_path_query(j, 'strict $.**."Index Name"') x;
  p := concat_ws(' | ', p,
    (SELECT string_agg(DISTINCT x #>> '{}', ',') FROM jsonb_path_query(j, 'strict $.**."Exec Method"') x),
    j->0->'Plan'->>'Node Type', j->0->'Plan'->'Plans'->0->>'Node Type',
    j->0->'Plan'->'Plans'->0->'Plans'->0->>'Node Type');
  INSERT INTO results VALUES (ds, engine, label, scope,
    round((SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY v) FROM unnest(t) v)::numeric, 2),
    round((SELECT max(v) FROM unnest(t) v), 2),
    (j->0->'Plan'->>'Actual Rows')::numeric::int, p);
END $$ LANGUAGE plpgsql;

-- Время сборки индекса: секунды и размер.
CREATE OR REPLACE FUNCTION build(ds text, engine text, idx text, ddl text) RETURNS void AS $$
DECLARE t0 timestamptz := clock_timestamp();
BEGIN
  EXECUTE ddl;
  INSERT INTO builds VALUES
    (ds, engine, idx || ' build', round(extract(epoch FROM clock_timestamp() - t0)::numeric, 1), 's'),
    (ds, engine, idx || ' size', round(pg_relation_size(idx::regclass) / 1048576.0, 1), 'MB');
END $$ LANGUAGE plpgsql;
