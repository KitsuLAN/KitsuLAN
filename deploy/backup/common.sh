#!/bin/sh
# Общее для бэкапа и восстановления (Ш6ж): репозиторий и пароль.

# Пароль репозитория (Р252): задан — берётся; нет — создаётся один раз и кладётся в том.
# Без пароля бэкапы бесполезны: администратор обязан сохранить копию вне сервера.
password() {
  if [ -n "${RESTIC_PASSWORD:-}" ]; then
    export RESTIC_PASSWORD
    return
  fi
  file="${RESTIC_PASSWORD_FILE:-/secrets/restic-password}"
  if [ ! -s "$file" ]; then
    if [ "${1:-}" = required ]; then
      echo "Восстановление требует сохранённого пароля Restic" >&2
      exit 2
    fi
    mkdir -p "$(dirname "$file")"
    umask 077
    head -c 32 /dev/urandom | base64 > "$file"
    echo "================================================================"
    echo " Создан пароль репозитория бэкапа (Р252):"
    echo
    echo "   $(cat "$file")"
    echo
    echo " Сохраните его ВНЕ сервера: без него бэкапы не прочитать."
    echo " Он лежит в томе backup-secrets: $file"
    echo "================================================================"
  fi
  export RESTIC_PASSWORD_FILE="$file"
}

require_repository() {
  if [ -z "${RESTIC_REPOSITORY:-}" ]; then
    echo "бэкап: RESTIC_REPOSITORY не задан — куда класть снимки (sftp:…, rest:…, s3:…, rclone:…, /путь)" >&2
    exit 2
  fi
  export RESTIC_REPOSITORY
}

# Состояние бэкапа для ядра (Р297): файл на событие в каталоге данных ядра (том ядра смонтирован в
# /core), строки «ключ=значение». Ядро читает их раз в 10 минут (`Kitsulan.Health.Backup`) и
# показывает в /readyz и kitsulan-admin status. События: schedule, backup, check, read-check,
# restore-check.
STATUS_DIR=/core/backup-status

# status_write событие статус [шаг] [ключ=значение…]
status_write() {
  event=$1
  status=$2
  step=${3:-}
  shift 2
  [ $# -gt 0 ] && shift
  mkdir -p "$STATUS_DIR"
  tmp="$STATUS_DIR/.$event.tmp"
  {
    echo "status=$status"
    echo "at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "epoch=$(date -u +%s)"
    echo "step=$step"
    echo "interval_hours=${BACKUP_INTERVAL_HOURS:-24}"
    for pair in "$@"; do echo "$pair"; done
  } > "$tmp"
  chmod 644 "$tmp"
  mv "$tmp" "$STATUS_DIR/$event"
}

# status_value событие ключ — значение из прошлой записи события.
status_value() {
  sed -n "s/^$2=//p" "$STATUS_DIR/$1" 2>/dev/null | head -n 1
}

# status_due событие дней — пора: события не было или последнее старше стольких дней.
status_due() {
  epoch=$(status_value "$1" epoch)
  [ -z "$epoch" ] && return 0
  [ $(( $(date -u +%s) - epoch )) -ge $(( $2 * 86400 )) ]
}

# Оглавление дампа для восстановления ролью ядра (Р311): без записей суперпользователя `postgres`. Это
# расширения образа (`paradedb` и его служебная таблица у `pg_search`) — они уже есть в каждой базе из
# `template1`, а роль ядра не суперпользователь и пересоздать их не может. На томах до Р311 роли
# `postgres` нет, и пропускать нечего.
restore_list() {
  pg_restore --list "$1" | awk '/^;/ || $NF != "postgres"' > "$2"
}

# Корзина узла Kitsunebi для rclone (Р346) — из KITSUNEBI_S3_*, как у самого узла; ключ — только в
# окружении. $kitsunebi_shards — каталог шардов в ней (`<префикс>shards`).
kitsunebi_remote() {
  : "${KITSUNEBI_S3_BUCKET:?нет KITSUNEBI_S3_BUCKET — корзины узла нет (deploy/compose.s3.yaml)}"
  path_style=true
  [ "${KITSUNEBI_S3_PATH_STYLE:-true}" = false ] && path_style=false
  export RCLONE_CONFIG_KITSUNEBI_TYPE=s3 RCLONE_CONFIG_KITSUNEBI_PROVIDER=Other \
    RCLONE_CONFIG_KITSUNEBI_ENDPOINT="${KITSUNEBI_S3_ENDPOINT:?нет KITSUNEBI_S3_ENDPOINT}" \
    RCLONE_CONFIG_KITSUNEBI_REGION="${KITSUNEBI_S3_REGION:-us-east-1}" \
    RCLONE_CONFIG_KITSUNEBI_ACCESS_KEY_ID="${KITSUNEBI_S3_ACCESS_KEY_ID:?нет KITSUNEBI_S3_ACCESS_KEY_ID}" \
    RCLONE_CONFIG_KITSUNEBI_SECRET_ACCESS_KEY="${KITSUNEBI_S3_SECRET_ACCESS_KEY:?нет KITSUNEBI_S3_SECRET_ACCESS_KEY}" \
    RCLONE_CONFIG_KITSUNEBI_FORCE_PATH_STYLE="$path_style" \
    RCLONE_CONFIG_KITSUNEBI_NO_CHECK_BUCKET=true
  prefix=$(printf '%s' "${KITSUNEBI_S3_PREFIX:-}" | sed 's#^/*##; s#/*$##')
  kitsunebi_shards="kitsunebi:$KITSUNEBI_S3_BUCKET/${prefix:+$prefix/}shards"
}

# Общая блокировка для расписания, ручного запуска, А3 и восстановления.
lock_data() {
  exec 9>/kitsunebi/.backup.lock
  flock -n 9 || { echo "Уже выполняется копирование или восстановление" >&2; exit 1; }
}

# Полный комплект узла К9. SQLite открываем только для чтения, чтобы случайно
# не создать пустую базу при неверном пути. Секрет в журналы не выводим.
node_snapshot_check() {
  test "$(cat "$1/kitsunebi-format")" = 2
  test "$(wc -c <"$1/kitsunebi-node_key")" -eq 32
  test "$(sqlite3 -readonly "$1/kitsunebi-traffic.sqlite3" 'PRAGMA integrity_check')" = ok
  sqlite3 -readonly "$1/kitsunebi-traffic.sqlite3" \
    'SELECT incoming,outgoing,day FROM traffic LIMIT 0;
     SELECT issuer,incoming,outgoing,weight,policy FROM bandwidth LIMIT 0;'
  test "$(sqlite3 -readonly "$1/kitsunebi-index.sqlite3" 'PRAGMA integrity_check')" = ok
  test "$(sqlite3 -readonly "$1/kitsunebi-index.sqlite3" '
    WITH usage AS (SELECT n.issuer,sum(o.size) bytes,count(*) files
      FROM publisher_namespaces n JOIN objects o USING(ns)
      WHERE o.on_node=1 GROUP BY n.issuer)
    SELECT NOT EXISTS(SELECT 1 FROM publisher_quotas q LEFT JOIN usage u USING(issuer)
      WHERE q.used_bytes!=coalesce(u.bytes,0) OR q.files!=coalesce(u.files,0))
      AND NOT EXISTS(SELECT 1 FROM publisher_namespaces n
        LEFT JOIN publisher_quotas q USING(issuer) WHERE q.issuer IS NULL);')" = 1
}

# Допускаем более длинный активный шард из онлайн-снимка.
# До замены томов сверяем все необходимые удалённые шарды одним списком.
check_shards() {
  sqlite3 -readonly "$1/work/kitsunebi-index.sqlite3" -separator ' ' \
    "SELECT printf('%08d',id),length FROM shards WHERE retired_at IS NULL AND length>0" >"$1/required"
  : >"$1/remote"
  while read -r name bytes; do
    file="$1/kitsunebi/shards/$name.shard"
    if [ -f "$file" ]; then
      test "$(stat -c %s "$file")" -ge "$bytes" || {
        echo "Неполный локальный шард $name" >&2
        exit 1
      }
    else
      echo "$name $bytes" >>"$1/remote"
    fi
  done <"$1/required"
  if [ -s "$1/remote" ]; then
    kitsunebi_remote
    rclone lsf --files-only --format ps --separator ' ' "$kitsunebi_shards" >"$1/available"
    awk 'NR==FNR {need["s" $1]=$2; next}
         ("s" $1) in need && $2 >= need["s" $1] {delete need["s" $1]}
         END {for (i in need) {print "Нет полного шарда S3 " substr(i,2); exit 1}}' \
        "$1/remote" "$1/available" >&2
  fi
}
