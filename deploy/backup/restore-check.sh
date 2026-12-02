#!/bin/sh
# Пробное восстановление (Р297): дамп базы из последнего снимка разворачивается во временную базу
# того же Postgres, в ней должны найтись пользователи; затем временная база удаляется. Боевые
# данные не трогает; места на диске нужно ещё на одну копию базы, пока идёт проверка. Итог — в
# состояние бэкапа для ядра (restore-check). Сам — раз в месяц после бэкапа; вручную:
#
#   docker compose --profile backup run --rm backup restore-check.sh
set -eu
. /usr/local/bin/common.sh
require_repository
password

db=kitsulan_restore_check
dump=/tmp/restore-check.dump
list=/tmp/restore-check.list
step=restic-dump

finish() {
  code=$?
  rm -f "$dump" "$list"
  dropdb --if-exists "$db" >/dev/null 2>&1 || true
  if [ "$code" -ne 0 ]; then
    status_write restore-check failed "$step"
    echo "пробное восстановление: не удалось на шаге $step" >&2
  fi
}
trap finish EXIT

restic dump --tag kitsulan --host kitsulan latest /work/postgres.dump > "$dump"

step=createdb
dropdb --if-exists "$db"
createdb "$db"

step=pg_restore
restore_list "$dump" "$list"
pg_restore --dbname="$db" --no-owner --exit-on-error --use-list="$list" "$dump"

step=users
users=$(psql --dbname="$db" --no-align --tuples-only --command="SELECT count(*) FROM users")
[ "$users" -gt 0 ]

status_write restore-check ok "" "users=$users"
echo "пробное восстановление: база из снимка развернулась, пользователей — $users"
