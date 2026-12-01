#!/bin/sh
# Один бэкап сервера (Ш6ж). Снимок restic содержит:
#   /work/postgres.dump            — pg_dump базы ядра (формат custom);
#   /work/kitsunebi-index.sqlite3  — индекс Kitsunebi онлайн-бэкапом SQLite;
#   /core                          — каталог данных ядра (ключ сервера);
#   /kitsunebi/shards              — шарды Kitsunebi.
# Пока идёт копия, узел не удаляет старые шарды (метка .backup-hold): снимок индекса найдёт все свои
# куски. Затем — хранение (forget --prune) и копия во второй репозиторий, если он задан.
#
# Проверки после удачного бэкапа (Р297): каждый раз — `restic check` (структура хранилища), раз в
# неделю — чтение 10% данных, раз в месяц — пробное восстановление базы (restore-check.sh). Их
# неудача бэкап не отменяет, но видна ядру. `--quick` — без проверок (снимок перед обновлением).
# Итог каждого шага — в состояние бэкапа для ядра (common.sh, status_write).
set -eu
. /usr/local/bin/common.sh
require_repository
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

if ! restic cat config >/dev/null 2>&1; then
  echo "бэкап: репозиторий пуст — создаю"
  restic init
fi

mkdir -p "$work"
find "$work" -mindepth 1 -delete

step=pg_dump
echo "бэкап: Postgres"
pg_dump --format=custom --file="$work/postgres.dump"

touch "$hold"

step=kitsunebi-index
echo "бэкап: индекс Kitsunebi"
sqlite3 /kitsunebi/index.sqlite3 ".backup '$work/kitsunebi-index.sqlite3'"

step=restic-backup
echo "бэкап: снимок restic"
restic backup --tag kitsulan --host kitsulan "$work" /core /kitsunebi/shards

rm -f "$hold"

step=forget
echo "бэкап: хранение — ${BACKUP_KEEP_DAILY:-7} дн., ${BACKUP_KEEP_WEEKLY:-4} нед., ${BACKUP_KEEP_MONTHLY:-6} мес."
restic forget --tag kitsulan --host kitsulan --prune \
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
    --keep-daily "${BACKUP_KEEP_DAILY:-7}" \
    --keep-weekly "${BACKUP_KEEP_WEEKLY:-4}" \
    --keep-monthly "${BACKUP_KEEP_MONTHLY:-6}"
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
