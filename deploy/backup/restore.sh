#!/bin/sh
# Восстановление сервера из снимка restic (Ш6ж). Заменяет данные ядра и Kitsunebi и базу Postgres —
# поэтому только с --yes. Перед запуском остановите ядро, узел и пира узла (Postgres — запущен):
#
#   docker compose stop core kitsunebi kitsunebi-peer
#   docker compose --profile backup run --rm backup restore.sh [снимок] --yes
#   docker compose up -d
#
# Снимок — id из `restic snapshots` или latest (по умолчанию).
set -eu
. /usr/local/bin/common.sh
require_repository
password

snapshot=latest
confirmed=no
for arg in "$@"; do
  case "$arg" in
    --yes) confirmed=yes ;;
    *) snapshot="$arg" ;;
  esac
done
if [ "$confirmed" != yes ]; then
  echo "восстановление заменит базу, ключ сервера и файлы Kitsunebi снимком $snapshot." >&2
  echo "остановите core, kitsunebi и kitsunebi-peer и повторите с --yes" >&2
  exit 2
fi

target=/restore
mkdir -p "$target"
find "$target" -mindepth 1 -delete
echo "восстановление: снимок $snapshot"
restic restore "$snapshot" --target "$target"

echo "восстановление: ключ и данные ядра"
find /core -mindepth 1 -delete
cp -a "$target/core/." /core/

echo "восстановление: Kitsunebi"
rm -rf /kitsunebi/shards
rm -f /kitsunebi/index.sqlite3 /kitsunebi/index.sqlite3-wal /kitsunebi/index.sqlite3-shm /kitsunebi/.backup-hold
# Учёт Litestream (файлы в S3, Р345) — от прежней базы: с восстановленной копия начнётся заново.
rm -rf /kitsunebi/.index.sqlite3-litestream
cp -a "$target/kitsunebi/shards" /kitsunebi/shards
cp "$target/work/kitsunebi-index.sqlite3" /kitsunebi/index.sqlite3
# Владелец — пользователь узла (как у каталога данных).
chown -R "$(stat -c %u:%g /kitsunebi)" /kitsunebi/shards /kitsunebi/index.sqlite3

echo "восстановление: Postgres"
restore_list "$target/work/postgres.dump" "$target/work/postgres.list"
pg_restore --clean --if-exists --no-owner --use-list="$target/work/postgres.list" \
  --dbname="${PGDATABASE:-kitsulan}" "$target/work/postgres.dump"

find "$target" -mindepth 1 -delete
echo "восстановление: готово — запустите сервер: docker compose up -d"
