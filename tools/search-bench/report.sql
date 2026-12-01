-- Сводка: по набору — запрос × движок (медиана / худший из 6 прогонов, мс).
\pset pager off
\pset null '—'
SELECT dataset, label, scope,
  max(CASE engine WHEN 'gin'     THEN median_ms || ' / ' || max_ms END) AS "gin (сейчас)",
  max(CASE engine WHEN 'gin-fts' THEN median_ms || ' / ' || max_ms END) AS "gin без ILIKE",
  max(CASE engine WHEN 'rum'     THEN median_ms || ' / ' || max_ms END) AS rum,
  max(CASE engine WHEN 'bm25'    THEN median_ms || ' / ' || max_ms END) AS "pg_search",
  max(rows) AS rows
FROM results
WHERE dataset = :'ds'
GROUP BY dataset, label, scope
ORDER BY label, scope;

SELECT engine, what, value, unit FROM builds WHERE dataset = :'ds' ORDER BY engine, what;

-- Планы, где ожидаемый путь не взят.
SELECT engine, label, scope, plan FROM results
WHERE dataset = :'ds' AND (
  (engine = 'bm25' AND plan NOT LIKE '%TopK%' AND label NOT LIKE 'число точное%')
  OR (engine = 'rum' AND plan NOT LIKE '%_rum%')
  OR plan = 'timeout')
ORDER BY engine, label;
