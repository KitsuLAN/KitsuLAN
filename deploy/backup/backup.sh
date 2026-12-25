#!/bin/sh
# Один бэкап сервера (Ш6ж). Снимок restic содержит:
#   /work/postgres.dump            — pg_dump базы ядра (формат custom);
#   /work/kitsunebi-index.sqlite3  — индекс Kitsunebi онлайн-бэкапом SQLite;
#   /work/kitsunebi-traffic.sqlite3 — трафик и ограничения полосы;
#   /work/kitsunebi-node_key       — секрет коротких ключей;
#   /core                          — каталог данных ядра (ключ сервера);
#   /kitsunebi/shards              — шарды Kitsunebi.
# Пока идёт копия, узел не удаляет старые шарды (метка .backup-hold): снимок индекса найдёт все свои
# куски. Затем — хранение (forget --prune) и копия во второй репозиторий, если он задан.
#
# Файлы в S3 (Р345, Р346): шардов на диске почти нет — они в корзине, и restic их не хранит. Время
# снимка — момент перед копией индекса; после хранения время самого старого снимка уходит узлу
# (/kitsunebi/.backup-keep-since): объект шарда, нужный хоть одному хранимому снимку, узел не удаляет.
# Зеркало корзины (BACKUP_S3_MIRROR) — шарды индекса снимка докопируются во второе хранилище (rclone).
#
# Проверки после удачного бэкапа (Р297): каждый раз — `restic check` (структура хранилища), раз в
# неделю — чтение 10% данных, раз в месяц — пробное восстановление базы (restore-check.sh). Их
# неудача бэкап не отменяет, но видна ядру. `--quick` — без проверок (снимок перед обновлением).
# Итог каждого шага — в состояние бэкапа для ядра (common.sh, status_write).
set -eu
. /usr/local/bin/common.sh
require_repository
lock_data
password

quick=no
[ "${1:-}" = "--quick" ] && quick=yes

work=/work
hold=/kitsunebi/.backup-hold
step=repository
last_ok=$(status_value backup last_ok_at)

finish() {
  code=$?
  rm -f "$hold"
  find "$work" -mindepth 1 -delete 2>/dev/null || true
  if [ "$code" -ne 0 ]; then
    status_write backup failed "$step" "last_ok_at=$last_ok"
    echo "бэкап: не удался на шаге $step" >&2
  fi
}
trap finish EXIT

# Зеркало корзины (Р346): шарды из индекса этого снимка — и те, что узел держит для прежних снимков, —
# докопируются во второе хранилище (BACKUP_S3_MIRROR, rclone `remote:путь`, настройки — rclone.conf).
# Шарды неизменяемы: каждый копируется один раз, изменённый — ошибка (`--immutable`). Из зеркала
# удаляются только шарды, которых нет в индексе снимка и чей номер не больше наибольшего в нём, —
# удалённые самим узлом после срока бэкапов. Решает индекс, а не список корзины: опустевшая корзина
# зеркало не очистит. Шард, которого нет ни в корзине, ни на диске узла, — ошибка шага.
s3_mirror() {
  echo "бэкап: зеркало шардов S3"
  export LC_ALL=C
  kitsunebi_remote
  source=$kitsunebi_shards
  target="${BACKUP_S3_MIRROR%/}/shards"

  # Имена объектов — номер шарда восемью цифрами (`Kitsunebi.S3.shard_key/1`).
  sqlite3 "$work/kitsunebi-index.sqlite3" \
    "SELECT printf('%08d', id) FROM shards WHERE sealed = 1 ORDER BY 1" >"$work/mirror-keep"
  # Корзина не ответила — ошибка шага; зеркала ещё нет (первый проход) — оно пустое.
  rclone lsf --files-only "$source" >"$work/mirror-source.raw"
  sort "$work/mirror-source.raw" >"$work/mirror-source"
  rclone lsf --files-only "$target" >"$work/mirror-target.raw" 2>/dev/null || : >"$work/mirror-target.raw"
  sort "$work/mirror-target.raw" >"$work/mirror-target"

  # В корзине нет — допустимо, только если шард ещё на диске узла (перенос в S3 не закончен).
  comm -23 "$work/mirror-keep" "$work/mirror-source" | while read -r name; do
    [ -f "/kitsunebi/shards/$name.shard" ] || echo "$name"
  done >"$work/mirror-missing"
  if [ -s "$work/mirror-missing" ]; then
    echo "бэкап: шардов нет ни в корзине, ни на диске: $(tr '\n' ' ' <"$work/mirror-missing")" >&2
    return 1
  fi

  comm -12 "$work/mirror-keep" "$work/mirror-source" | comm -23 - "$work/mirror-target" >"$work/mirror-copy"
  if [ -s "$work/mirror-copy" ]; then
    echo "бэкап: в зеркало — шардов $(wc -l <"$work/mirror-copy")"
    rclone copy --immutable --files-from "$work/mirror-copy" "$source" "$target"
  fi

  last=$(tail -n 1 "$work/mirror-keep")
  comm -13 "$work/mirror-keep" "$work/mirror-target" | awk -v last="${last:-0}" '$0 + 0 <= last + 0' \
    >"$work/mirror-delete"
  if [ -s "$work/mirror-delete" ]; then
    echo "бэкап: из зеркала — удалённых узлом шардов $(wc -l <"$work/mirror-delete")"
    rclone delete --files-from "$work/mirror-delete" "$target"
  fi
}

if ! restic cat config >/dev/null 2>&1; then
  echo "бэкап: репозиторий пуст — создаю"
  restic init
fi

mkdir -p "$work"
chmod 700 "$work"
find "$work" -mindepth 1 -delete

touch "$hold"
case "${BACKUP_CLIENT_DIR:-}" in
  ./web/*)
    step=manifest
    revision=${BACKUP_CLIENT_DIR#./web/}
    printf '%s\n' "$revision" | grep -Eq '^[0-9a-f]{40}$'
    printf '%s\n' "$revision" >"$work/revision"
    date -u +%s >"$work/started"
    (cd /core && sha256sum instance_ed25519 instance_mldsa44 secret_key_base) >"$work/identity.sha256"
    ;;
esac

step=pg_dump
echo "бэкап: Postgres"
pg_dump --format=custom --file="$work/postgres.dump"

step=kitsunebi-index
echo "бэкап: индекс Kitsunebi"
# Время снимка — до копии индекса (Р346): шард, списанный раньше, этому снимку не нужен.
snapshot_time=$(date -u '+%Y-%m-%d %H:%M:%S')
old_umask=$(umask)
umask 077
sqlite3 -readonly -cmd '.timeout 10000' /kitsunebi/index.sqlite3 ".backup '$work/kitsunebi-index.sqlite3'"
step=kitsunebi-traffic
sqlite3 -readonly -cmd '.timeout 10000' /kitsunebi/traffic.sqlite3 ".backup '$work/kitsunebi-traffic.sqlite3'"
step=kitsunebi-verify
cp /kitsunebi/node_key "$work/kitsunebi-node_key"
printf '2\n' >"$work/kitsunebi-format"
node_snapshot_check "$work"
umask "$old_umask"

step=restic-backup
echo "бэкап: снимок restic"
TZ=UTC restic backup --tag kitsulan --host kitsulan --time "$snapshot_time" "$work" /core /kitsunebi/shards

rm -f "$hold"

step=forget
echo "бэкап: хранение — ${BACKUP_KEEP_DAILY:-7} дн., ${BACKUP_KEEP_WEEKLY:-4} нед., ${BACKUP_KEEP_MONTHLY:-6} мес."
restic forget --tag kitsulan --host kitsulan --prune \
  --keep-last "${BACKUP_KEEP_LAST:-0}" \
  --keep-daily "${BACKUP_KEEP_DAILY:-7}" \
  --keep-weekly "${BACKUP_KEEP_WEEKLY:-4}" \
  --keep-monthly "${BACKUP_KEEP_MONTHLY:-6}"

if [ -n "${RESTIC_REPOSITORY_2:-}" ]; then
  step=second-repository
  echo "бэкап: второй репозиторий"
  if ! restic -r "$RESTIC_REPOSITORY_2" cat config >/dev/null 2>&1; then
    restic -r "$RESTIC_REPOSITORY_2" init --from-repo "$RESTIC_REPOSITORY" --copy-chunker-params
  fi
  restic -r "$RESTIC_REPOSITORY_2" copy --from-repo "$RESTIC_REPOSITORY" --tag kitsulan latest
  restic -r "$RESTIC_REPOSITORY_2" forget --tag kitsulan --host kitsulan --prune \
    --keep-last "${BACKUP_KEEP_LAST:-0}" \
    --keep-daily "${BACKUP_KEEP_DAILY:-7}" \
    --keep-weekly "${BACKUP_KEEP_WEEKLY:-4}" \
    --keep-monthly "${BACKUP_KEEP_MONTHLY:-6}"
fi

# Удержание шардов в S3 (Р346): время самого старого хранимого снимка в обоих репозиториях — узлу. Шаг не
# прошёл — у узла остаётся прежнее время, и он держит больше, а не меньше.
step=keep-since
restic snapshots --tag kitsulan --host kitsulan --json >"$work/snapshots.json"
if [ -n "${RESTIC_REPOSITORY_2:-}" ]; then
  restic -r "$RESTIC_REPOSITORY_2" snapshots --tag kitsulan --host kitsulan --json >"$work/snapshots-2.json"
else
  echo '[]' >"$work/snapshots-2.json"
fi
oldest=$(sqlite3 :memory: "SELECT min(t) FROM (
  SELECT unixepoch(json_extract(value, '\$.time')) AS t FROM json_each(readfile('$work/snapshots.json'))
  UNION ALL
  SELECT unixepoch(json_extract(value, '\$.time')) FROM json_each(readfile('$work/snapshots-2.json')))")
if [ -n "$oldest" ]; then
  printf '%s\n' "$oldest" >/kitsunebi/.backup-keep-since.tmp
  mv /kitsunebi/.backup-keep-since.tmp /kitsunebi/.backup-keep-since
  echo "бэкап: самый старый снимок — $(date -u -d "@$oldest" '+%Y-%m-%d %H:%M') UTC"
fi

if [ -n "${BACKUP_S3_MIRROR:-}" ]; then
  step=s3-mirror
  s3_mirror
fi

find "$work" -mindepth 1 -delete
last_ok=$(date -u +%Y-%m-%dT%H:%M:%SZ)
status_write backup ok "" "last_ok_at=$last_ok"
echo "бэкап: готово"

[ "$quick" = yes ] && exit 0

echo "бэкап: проверка хранилища"
if restic check; then status_write check ok; else status_write check failed check; fi

if status_due read-check 7; then
  echo "бэкап: раз в неделю — чтение 10% данных хранилища"
  if restic check --read-data-subset=10%; then
    status_write read-check ok
  else
    status_write read-check failed read-data
  fi
fi

if status_due restore-check 30; then
  echo "бэкап: раз в месяц — пробное восстановление базы"
  restore-check.sh || true
fi
