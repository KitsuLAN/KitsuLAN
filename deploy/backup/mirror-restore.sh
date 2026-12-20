#!/bin/sh
# Корзина Kitsunebi пропала (Р346): шарды из зеркала (BACKUP_S3_MIRROR) — в корзину узла (KITSUNEBI_S3_*,
# уже новую). Затем restore.sh: индекс Kitsunebi, база и данные ядра — из снимка restic. Узел остановлен:
#
#   docker compose stop core kitsunebi kitsunebi-peer
#   docker compose --profile backup run --rm backup mirror-restore.sh --yes
#   docker compose --profile backup run --rm backup restore.sh --yes
#
# В корзине уже есть объект с тем же именем, но другой — ошибка (`--immutable`): ничего не перезаписывается.
set -eu
. /usr/local/bin/common.sh

: "${BACKUP_S3_MIRROR:?нет BACKUP_S3_MIRROR — зеркала нет}"
kitsunebi_remote
if [ "${1:-}" != --yes ]; then
  echo "шарды из зеркала ${BACKUP_S3_MIRROR%/}/shards будут скопированы в $kitsunebi_shards" >&2
  echo "остановите core, kitsunebi и kitsunebi-peer и повторите с --yes" >&2
  exit 2
fi

lock_data
echo "зеркало: шарды → $kitsunebi_shards"
rclone copy --immutable "${BACKUP_S3_MIRROR%/}/shards" "$kitsunebi_shards"
rclone check --download --one-way "${BACKUP_S3_MIRROR%/}/shards" "$kitsunebi_shards"
echo "зеркало: готово — теперь restore.sh: индекс из снимка restic"
