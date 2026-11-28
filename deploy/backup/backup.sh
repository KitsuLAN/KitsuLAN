#!/bin/sh
# Один бэкап сервера (Ш6ж). Снимок restic содержит:
#   /work/postgres.dump            — pg_dump базы ядра (формат custom);
#   /work/kitsunebi-index.sqlite3  — индекс Kitsunebi онлайн-бэкапом SQLite;
#   /core                          — каталог данных ядра (ключ сервера);
#   /kitsunebi/shards              — шарды Kitsunebi.
# Пока идёт копия, узел не удаляет старые шарды (метка .backup-hold): снимок индекса найдёт все свои
# куски. Затем — хранение (forget --prune) и копия во второй репозиторий, если он задан.
set -eu
. /usr/local/bin/common.sh
require_repository
password

if ! restic cat config >/dev/null 2>&1; then
  echo "бэкап: репозиторий пуст — создаю"
  restic init
fi

work=/work
mkdir -p "$work"
find "$work" -mindepth 1 -delete

echo "бэкап: Postgres"
pg_dump --format=custom --file="$work/postgres.dump"

hold=/kitsunebi/.backup-hold
touch "$hold"
trap 'rm -f "$hold"' EXIT

echo "бэкап: индекс Kitsunebi"
sqlite3 /kitsunebi/index.sqlite3 ".backup '$work/kitsunebi-index.sqlite3'"

echo "бэкап: снимок restic"
restic backup --tag kitsulan --host kitsulan "$work" /core /kitsunebi/shards

rm -f "$hold"
trap - EXIT

echo "бэкап: хранение — ${BACKUP_KEEP_DAILY:-7} дн., ${BACKUP_KEEP_WEEKLY:-4} нед., ${BACKUP_KEEP_MONTHLY:-6} мес."
restic forget --tag kitsulan --host kitsulan --prune \
  --keep-daily "${BACKUP_KEEP_DAILY:-7}" \
  --keep-weekly "${BACKUP_KEEP_WEEKLY:-4}" \
  --keep-monthly "${BACKUP_KEEP_MONTHLY:-6}"

if [ -n "${RESTIC_REPOSITORY_2:-}" ]; then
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
echo "бэкап: готово"
