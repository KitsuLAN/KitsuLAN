#!/bin/sh
# Обновление сервера (Р297): сборка, снимок, запуск новой версии. Миграции базы ядро выполняет при
# запуске, и они необратимы — поэтому перед запуском снимок:
#
#   * бэкап включён (RESTIC_REPOSITORY в deploy/.env или окружении) — внеочередной бэкап restic;
#   * нет — дамп базы в deploy/pre-update/ (хранятся три последних): откатить неудачную миграцию.
#
# Код не обновляет: какую версию ставить, решает администратор (git pull, git checkout).
#
#   git pull && deploy/update.sh
#
# Аргументы уходят в deploy/build.sh (например, --no-cache).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

compose() { docker compose -f deploy/compose.yaml "$@"; }

echo "обновление: сборка образов — старая версия пока работает"
deploy/build.sh "$@"

if compose --profile backup run --rm --no-deps --entrypoint sh backup -c 'test -n "$RESTIC_REPOSITORY"' \
  >/dev/null 2>&1; then
  echo "обновление: внеочередной бэкап"
  compose --profile backup run --rm backup backup.sh --quick
else
  dir=deploy/pre-update
  mkdir -p "$dir"
  file="$dir/$(date -u +%Y%m%dT%H%M%SZ)-$(git rev-parse --short=12 HEAD).dump"
  echo "обновление: бэкап не включён — дамп базы в $file"
  compose exec -T postgres pg_dump --username=kitsulan --format=custom kitsulan > "$file.tmp"
  mv "$file.tmp" "$file"
  # Три последних дампа; старые — прочь.
  ls -1t "$dir"/*.dump | tail -n +4 | while read -r old; do rm -f "$old"; done
fi

echo "обновление: запуск новой версии"
compose up -d

echo "обновление: жду готовности ядра"
tries=0
until compose exec -T core curl -fsS http://localhost:4000/readyz >/dev/null 2>&1; do
  tries=$((tries + 1))
  if [ "$tries" -ge 60 ]; then
    echo "обновление: ядро не готово за 2 минуты — журнал: docker compose -f deploy/compose.yaml logs core" >&2
    exit 1
  fi
  sleep 2
done
compose exec -T core curl -fsS http://localhost:4000/readyz
echo
echo "обновление: готово"
