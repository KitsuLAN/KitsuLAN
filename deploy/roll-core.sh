#!/bin/sh
# Копии ядра кластера — по одной (Р354): рядом со старыми поднимается новая копия из нового образа и ждёт,
# пока готова сама (`/readyz`: база пишет, копия вступила в кластер — Р355); затем одна старая
# останавливается плавно (`docker stop`: выходит из кластера, отпускает места, клиентам — `Reconnect`, Р343)
# и убирается. Так, пока не заменены все: в каждый момент работает не меньше
# копий, чем было, а клиенты переходят на соседние, не замечая обновления. Остальные службы не трогает.
#
# Файлы Compose — из COMPOSE_FILE (у кластера: deploy/compose.yaml:deploy/compose.cluster.yaml); образ уже
# собран (deploy/build.sh). Зовёт его deploy/update.sh; можно и отдельно:
#
#   COMPOSE_FILE=deploy/compose.yaml:deploy/compose.cluster.yaml deploy/roll-core.sh
#
# Номера копий после обновления — новые (`docker compose ps core`).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

: "${COMPOSE_FILE:=deploy/compose.yaml:deploy/compose.cluster.yaml}"
export COMPOSE_FILE

running() { docker compose ps -q core; }

# Готовность самой копии: база пишет и копия вступила в состав кластера (`cluster` — `ok`). Kitsunebi и LiveKit —
# общие для всех копий: их сбой замену копий не держит (новая копия от этого не лучше старой).
copy_ready() {
  body=$(docker exec "$1" curl -s http://localhost:4000/readyz 2>/dev/null) || return 1
  case "$body" in *'"database":"ok"'*) ;; *) return 1 ;; esac
  case "$body" in *'"cluster":"ok"'* | *'"cluster":"off"'*) return 0 ;; *) return 1 ;; esac
}

wait_ready() {
  tries=0
  until copy_ready "$1"; do
    tries=$((tries + 1))
    if [ "$tries" -ge 60 ]; then
      echo "обновление: копия ядра $1 не готова за 2 минуты — журнал: docker logs $1" >&2
      exit 1
    fi
    sleep 2
  done
}

old=$(running)
count=$(printf '%s\n' "$old" | grep -c . || true)
if [ "$count" -eq 0 ]; then
  echo "обновление: копий ядра нет — запустите кластер: docker compose up -d" >&2
  exit 1
fi

step=0
for id in $old; do
  step=$((step + 1))
  before=$(running)
  docker compose up -d --no-deps --no-recreate --scale core=$((count + 1)) core >/dev/null
  new=$(running | grep -vxF "$before" || true)
  if [ -z "$new" ]; then
    echo "обновление: новая копия ядра не появилась" >&2
    exit 1
  fi
  echo "обновление: копия $step из $count — новая $(docker inspect -f '{{.Name}}' "$new"), жду готовности"
  wait_ready "$new"
  echo "обновление: старая $(docker inspect -f '{{.Name}}' "$id") останавливается"
  docker stop "$id" >/dev/null
  docker rm "$id" >/dev/null
done

echo "обновление: все $count копий ядра — новые"
