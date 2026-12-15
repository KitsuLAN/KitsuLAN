#!/bin/sh
# Для одиночной установки А1 — release.py (А3), --notice-seconds 300.
# Ручная установка и кластер (Р297): сборка, снимок, запуск новой версии. Миграции базы ядро выполняет при
# запуске, и они необратимы — поэтому перед запуском снимок:
#
#   * бэкап включён (RESTIC_REPOSITORY в deploy/.env или окружении) — внеочередной бэкап restic;
#   * нет — дамп базы в deploy/pre-update/ (хранятся три последних): откатить неудачную миграцию.
#
# Код не обновляет: какую версию ставить, решает администратор (git pull, git checkout).
#
#   git pull && deploy/update.sh
#
# Кластер ядра (Р342) — с его файлами в COMPOSE_FILE: копии ядра меняются по одной (deploy/roll-core.sh,
# Р354), клиенты обновления не замечают.
#
#   COMPOSE_FILE=deploy/compose.yaml:deploy/compose.cluster.yaml deploy/update.sh
#
# Аргументы уходят в deploy/build.sh (например, --no-cache).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

if [ -n "${COMPOSE_FILE:-}" ]; then
  compose() { docker compose "$@"; }
else
  compose() { docker compose -f deploy/compose.yaml "$@"; }
fi

# Установка А1 на отдельном наборе локальных томов.
managed_web=no
if [ -z "${COMPOSE_ENV_FILES:-}" ] &&
   grep -qsE '^KITSULAN_CLIENT_DIR=\./web/[0-9a-f]{40}$' deploy/.env; then
  if [ -z "${COMPOSE_FILE:-}" ]; then
    exec python3 deploy/release.py update "$@"
  fi
  if [ -z "${KITSULAN_CLIENT_DIR:-}" ]; then
    deploy/check-alpha.sh
    managed_web=yes
  fi
fi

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

if [ "$managed_web" = yes ]; then deploy/web.sh; fi

if [ "$(compose ps -q core | grep -c . || true)" -gt 1 ]; then
  echo "обновление: кластер — копии ядра по одной"
  deploy/roll-core.sh
fi

echo "обновление: запуск новой версии"
compose up -d

echo "обновление: жду готовности ядра"
# Каждая копия; у кластера после замены по одной номера копий новые — по id контейнеров.
for id in $(compose ps -q core); do
  tries=0
  until docker exec "$id" curl -fsS http://localhost:4000/readyz >/dev/null 2>&1; do
    tries=$((tries + 1))
    if [ "$tries" -ge 60 ]; then
      echo "обновление: ядро не готово за 2 минуты — журнал: docker logs $id" >&2
      exit 1
    fi
    sleep 2
  done
  docker exec "$id" curl -fsS http://localhost:4000/readyz
  echo
done
echo "обновление: готово"
