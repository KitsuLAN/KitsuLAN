#!/bin/bash
# Один набор: run.sh TABLE DIST ROWS — данные, затем фазы gin → rum → bm25 (индексы по очереди).
set -euo pipefail
cd "$(dirname "$0")"
DS=$1 ROWS=$2
KB=${KB:?путь к kb.sqlite — переменная KB}
PROBES=probes_$DS.json
p() { docker exec -i -e PGOPTIONS="${PGOPTS:-}" kitsulan-search-bench psql -U postgres -d bench -v ON_ERROR_STOP=1 -q "$@"; }
log() { echo "[$(date +%H:%M:%S)] $DS: $*"; }

log "load $ROWS (kb)"
p -v t="$DS" < schema.sql
t0=$(date +%s)
python3 -I gen_kb.py "$KB" "$ROWS" 42 "$PROBES" | p -c "\copy $DS (channel_id, id, author_id, content, attachments) from stdin with (format csv)"
p -c "INSERT INTO builds VALUES ('$DS', 'table', 'load', $(( $(date +%s) - t0 )), 's')"
p -c "VACUUM ANALYZE $DS"
p -c "INSERT INTO builds VALUES ('$DS', 'table', 'heap size', round(pg_table_size('$DS') / 1048576.0, 1), 'MB')"
p -c "CREATE TABLE ${DS}_samples AS SELECT row_number() OVER () AS i, content FROM (SELECT content FROM $DS ORDER BY random() LIMIT 1000) s"

# Запись: 4 клиента по 20 с, по одному сообщению за транзакцию (synchronous_commit off — цена индексов, не fsync).
write_test() {
  local engine=$1
  local base; base=$(p -Atc "SELECT max(id) + 4096 FROM $DS")
  p -c "DROP SEQUENCE IF EXISTS ${DS}_ids; CREATE SEQUENCE ${DS}_ids START WITH $base INCREMENT BY 4096"
  printf '%s\n' '\set k random(1, 1000)' '\set ch random(1, 200)' \
    "INSERT INTO $DS (channel_id, id, content) SELECT :ch, nextval('${DS}_ids'), content FROM ${DS}_samples WHERE i = :k;" |
    docker exec -i kitsulan-search-bench sh -c 'cat > /tmp/ins.sql'
  local lsn0; lsn0=$(p -Atc "SELECT pg_current_wal_lsn()")
  local tps; tps=$(docker exec -e PGOPTIONS='-c synchronous_commit=off' kitsulan-search-bench \
    pgbench -n -c 4 -j 4 -T 20 -f /tmp/ins.sql -U postgres bench 2>/dev/null | awk '/^tps =/ {print $3}')
  p -c "INSERT INTO builds SELECT '$DS', '$engine', 'insert tps', round($tps), 'tps'"
  p -c "INSERT INTO builds SELECT '$DS', '$engine', 'wal per insert', round(pg_wal_lsn_diff(pg_current_wal_lsn(), '$lsn0') / greatest(count(*), 1) / 1024.0, 1), 'KB' FROM $DS WHERE id >= $base"
  p -c "DELETE FROM $DS WHERE id >= $base"
  p -c "VACUUM ANALYZE $DS"
}

queries() {
  local engine=$1
  python3 qgen_kb.py "$DS" "$engine" "$PROBES" | PGOPTS='-c statement_timeout=60s' p
}

log "gin"
p -c "SELECT build('$DS', 'gin', '${DS}_gin', 'CREATE INDEX ${DS}_gin ON $DS USING gin (search)')"
p -c "SELECT build('$DS', 'gin', '${DS}_trgm', 'CREATE INDEX ${DS}_trgm ON $DS USING gin (content gin_trgm_ops)')"
p -c "ANALYZE $DS"
queries gin
queries gin-fts
write_test gin
p -c "DROP INDEX ${DS}_gin"

log "rum"
p -c "SELECT build('$DS', 'rum', '${DS}_rum', 'CREATE INDEX ${DS}_rum ON $DS USING rum (search rum_tsvector_addon_ops, id) WITH (attach = ''id'', to = ''search'')')"
p -c "ANALYZE $DS"
queries rum
write_test rum
p -c "DROP INDEX ${DS}_rum; DROP INDEX ${DS}_trgm"

log "bm25"
p -c "SELECT build('$DS', 'bm25', '${DS}_bm25', 'CREATE INDEX ${DS}_bm25 ON $DS USING paradedb (id, channel_id, (content::pdb.simple(''stemmer=russian'')), (content::pdb.simple(''alias=content_en'', ''stemmer=english'')), (content::pdb.ngram(3, 3, ''alias=content_ngram'', ''positions=true'')))')"
p -c "ANALYZE $DS"
queries bm25
write_test bm25
log "done"
