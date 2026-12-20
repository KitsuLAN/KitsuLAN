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

snapshot=latest
confirmed=no
legacy=no
for arg in "$@"; do
  case "$arg" in
    --legacy) legacy=yes ;;
    --yes) confirmed=yes ;;
    *) snapshot="$arg" ;;
  esac
done
if [ "$confirmed" != yes ]; then
  echo "восстановление заменит базу, ключ сервера и файлы Kitsunebi снимком $snapshot." >&2
  echo "остановите core, kitsunebi и kitsunebi-peer и повторите с --yes" >&2
  exit 2
fi

case "$snapshot" in
  latest) ;;
  *[!0-9a-f]*|"") echo "Нужен ID снимка или latest" >&2; exit 2 ;;
esac
password required
lock_data
target=/restore
mkdir -p "$target"
chmod 700 "$target"
trap 'find "$target" -mindepth 1 -delete' EXIT
find "$target" -mindepth 1 -delete
echo "восстановление: снимок $snapshot"
restic restore --tag kitsulan --host kitsulan "$snapshot" --verify --target "$target"
test -d "$target/core"
test -s "$target/work/postgres.dump"
test -d "$target/kitsunebi/shards"
test -s "$target/work/kitsunebi-index.sqlite3"
if [ -f "$target/work/kitsunebi-format" ]; then
  node_snapshot_check "$target/work"
  legacy=no
elif [ "$legacy" = yes ] &&
     [ "$(sqlite3 -readonly "$target/work/kitsunebi-index.sqlite3" 'PRAGMA user_version')" = 14 ]; then
  test "$(sqlite3 -readonly "$target/work/kitsunebi-index.sqlite3" 'PRAGMA integrity_check')" = ok
  echo "Старый снимок. Узел создаст новый секрет коротких ключей и пустой учёт трафика." >&2
else
  echo "Нет полного комплекта Kitsunebi. Для старой схемы 14 укажите --legacy." >&2
  exit 1
fi
check_shards "$target"
pg_restore --list "$target/work/postgres.dump" >/dev/null
if [ -n "${RECOVERY_REVISION:-}" ]; then
  test "$(cat "$target/work/revision")" = "$RECOVERY_REVISION" || {
    echo "Ревизия снимка не совпадает с установленной" >&2
    exit 1
  }
  (cd "$target/core" && sha256sum -c "$target/work/identity.sha256")
fi

echo "восстановление: ключ и данные ядра"
find /core -mindepth 1 -delete
cp -a "$target/core/." /core/

echo "восстановление: Kitsunebi"
rm -rf /kitsunebi/shards /kitsunebi/cache
rm -f /kitsunebi/node_key /kitsunebi/traffic.sqlite3 /kitsunebi/traffic.sqlite3-wal /kitsunebi/traffic.sqlite3-shm
if [ "$legacy" = no ]; then
  cp "$target/work/kitsunebi-node_key" /kitsunebi/node_key
  cp "$target/work/kitsunebi-traffic.sqlite3" /kitsunebi/traffic.sqlite3
  chmod 600 /kitsunebi/node_key /kitsunebi/traffic.sqlite3
  chown "$(stat -c %u:%g /kitsunebi)" /kitsunebi/node_key /kitsunebi/traffic.sqlite3
fi
rm -f /kitsunebi/index.sqlite3 /kitsunebi/index.sqlite3-wal /kitsunebi/index.sqlite3-shm /kitsunebi/.backup-hold
# Учёт Litestream (файлы в S3, Р345) — от прежней базы: с восстановленной копия начнётся заново.
rm -rf /kitsunebi/.index.sqlite3-litestream
cp -a "$target/kitsunebi/shards" /kitsunebi/shards
cp "$target/work/kitsunebi-index.sqlite3" /kitsunebi/index.sqlite3
# Владелец — пользователь узла (как у каталога данных).
chown -R "$(stat -c %u:%g /kitsunebi)" /kitsunebi/shards /kitsunebi/index.sqlite3

echo "восстановление: Postgres"
restore_list "$target/work/postgres.dump" "$target/work/postgres.list"
pg_restore --exit-on-error --clean --if-exists --no-owner --use-list="$target/work/postgres.list" \
  --dbname="${PGDATABASE:-kitsulan}" "$target/work/postgres.dump"

if [ -n "${RECOVERY_REVISION:-}" ]; then
  (cd /core && sha256sum -c "$target/work/identity.sha256")
  users=$(psql -XAt -c 'SELECT count(*) FROM users')
  test "$users" -gt 0
  echo "Восстановлено пользователей — $users"
fi
if [ -z "${RECOVERY_REVISION:-}" ]; then
  echo "восстановление: готово — запустите сервер: docker compose up -d"
fi
