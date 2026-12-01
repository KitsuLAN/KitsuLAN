#!/bin/sh
# Сборка образов Compose с версией для GET /health: коммит, время коммита и
# признак незакоммиченных правок (время сборки ядро ставит само); то же —
# для Kitsunebi (статистика узла в панели администратора, Р299).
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

# Версия Kitsunebi (Р299): из его каталога, если KITSUNEBI_SOURCE — путь; из адреса git — только
# коммит ветки (`git ls-remote`). Не вышло — `unknown`.
source=${KITSUNEBI_SOURCE:-https://github.com/KitsuLAN/kitsunebi.git#main}
KITSUNEBI_COMMIT=unknown
KITSUNEBI_COMMIT_TIME=unknown
KITSUNEBI_DIRTY=false
if [ -d "$source" ]; then
  KITSUNEBI_COMMIT=$(git -C "$source" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)
  KITSUNEBI_COMMIT_TIME=$(git -C "$source" show -s --format=%cI HEAD 2>/dev/null || echo unknown)
  if [ -n "$(git -C "$source" status --porcelain 2>/dev/null)" ]; then KITSUNEBI_DIRTY=true; fi
else
  url=${source%%#*}
  ref=main
  case "$source" in *#*) ref=${source#*#} ;; esac
  commit=$(git ls-remote "$url" "$ref" 2>/dev/null | head -n 1 | cut -c1-12)
  if [ -n "$commit" ]; then KITSUNEBI_COMMIT=$commit; fi
fi
export KITSUNEBI_COMMIT KITSUNEBI_COMMIT_TIME KITSUNEBI_DIRTY

exec docker compose -f deploy/compose.yaml build "$@"
