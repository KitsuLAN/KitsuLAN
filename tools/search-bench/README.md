# Замер движков поиска (Р309)

Сравнение GIN + `pg_trgm`, RUM и ParadeDB `pg_search` на одних данных — `docs/REVIEW_search_engines.md`.

```bash
docker build -t kitsulan-search-bench:pg18 tools/search-bench
docker run -d --name kitsulan-search-bench --shm-size=2g -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_DB=bench \
  kitsulan-search-bench:pg18 -c shared_buffers=2GB -c effective_cache_size=6GB -c work_mem=32MB \
  -c maintenance_work_mem=2GB -c max_wal_size=16GB -c checkpoint_timeout=30min -c random_page_cost=1.1
docker exec -i kitsulan-search-bench psql -U postgres -d bench -c 'create extension pg_trgm; create extension rum'
docker exec -i kitsulan-search-bench psql -U postgres -d bench < tools/search-bench/setup.sql
tools/search-bench/run.sh r10 r 10000000                # синтетика: r — ближе к живому, p — слово в 80 %
KB=…/kb/data/kb.sqlite tools/search-bench/run_kb.sh k10 10000000   # окна живого текста kb (70 % ru, 30 % en)
docker exec -i kitsulan-search-bench psql -U postgres -d bench -v ds=k10 < tools/search-bench/report.sql
```

- `gen.py`, `gen_kb.py` — сообщения в CSV для `COPY`; `gen_kb.py` пишет слова для запросов в `probes_<набор>.json`.
- `qgen.py`, `qgen_kb.py` — запросы каждого движка в форме ядра; `setup.sql` — функция `bench`: 7 прогонов
  `EXPLAIN (ANALYZE, TIMING OFF)`, в счёт — 6 последних (планирование + исполнение), медиана и худший.
- `run.sh`, `run_kb.sh` — набор: данные, затем фазы gin → rum → bm25 с замером записи (`pgbench`, 4 клиента,
  20 с, `synchronous_commit=off`).
