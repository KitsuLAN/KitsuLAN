#!/bin/sh
# Сборка образов Compose с версией для GET /health: коммит, время коммита и
# признак незакоммиченных правок (время сборки ядро ставит само).
#
#   deploy/build.sh              собрать
#   deploy/build.sh --no-cache   аргументы уходят в docker compose build
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

KITSULAN_COMMIT=$(git rev-parse --short=12 HEAD)
KITSULAN_COMMIT_TIME=$(git show -s --format=%cI HEAD)
if [ -n "$(git status --porcelain)" ]; then KITSULAN_DIRTY=true; else KITSULAN_DIRTY=false; fi
export KITSULAN_COMMIT KITSULAN_COMMIT_TIME KITSULAN_DIRTY

exec docker compose -f deploy/compose.yaml build "$@"
