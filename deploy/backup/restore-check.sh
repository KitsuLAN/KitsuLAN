#!/bin/sh
# Пробное восстановление (Р297): дамп базы из последнего снимка разворачивается во временную базу
# того же Postgres, в ней должны найтись пользователи; затем временная база удаляется. Боевые
# данные не трогает. Нужны место под базу и рабочая копия SQLite. Итог — в
# состояние бэкапа для ядра (restore-check). Сам — раз в месяц после бэкапа; вручную:
#
#   docker compose --profile backup run --rm backup restore-check.sh
set -eu
. /usr/local/bin/common.sh
require_repository
password required

scratch=$(mktemp -d)
db=kitsulan_restore_$(basename "$scratch" | tr -cd '[:alnum:]')
created=no
dump=$scratch/work/postgres.dump
list=$scratch/restore-check.list
step=restic-restore

finish() {
  code=$?
  rm -rf "$scratch"
  if [ "$created" = yes ]; then dropdb "$db" || code=1; fi
  if [ "$code" -ne 0 ]; then
    status_write restore-check failed "$step"
    echo "пробное восстановление: не удалось на шаге $step" >&2
  fi
}
trap finish EXIT

restic restore --tag kitsulan --host kitsulan latest --include /work --verify --target "$scratch"

step=kitsunebi-verify
node_snapshot_check "$scratch/work"

step=createdb
createdb "$db"
created=yes

step=pg_restore
restore_list "$dump" "$list"
pg_restore --dbname="$db" --no-owner --exit-on-error --use-list="$list" "$dump"

step=users
users=$(psql --dbname="$db" --no-align --tuples-only --command="SELECT count(*) FROM users")
[ "$users" -gt 0 ]

step=dropdb
dropdb "$db"
created=no
status_write restore-check ok "" "users=$users"
echo "пробное восстановление: база из снимка развернулась, пользователей — $users"
