#!/bin/sh
# Сборка образов Compose с версией для GET /health: коммит, время коммита и
# признак незакоммиченных правок (время сборки ядро ставит само); то же —
# для Kitsunebi (статистика узла в панели администратора, Р299).
#
#   deploy/build.sh              собрать
#   deploy/build.sh --no-cache   аргументы уходят в docker compose build
#
# Для Kubernetes (Р344, deploy/helm/kitsulan) — образы с тегом и в реестр:
#
#   deploy/build.sh --tag 0.1.0                         kitsulan-core:0.1.0 и остальные — локально
#   deploy/build.sh --push registry.example/kitsulan    registry.example/kitsulan/kitsulan-core:<тег> …
#
# Тег по умолчанию — коммит (с `-dirty`, если есть незакоммиченные правки). Образы: postgres, core,
# kitsunebi, kitsunebi-peer и edge; край — вместе с веб-клиентом из KITSULAN_CLIENT_DIR
# (deploy/edge/Dockerfile.client), без него — пустой край, всё к ядру. Пушите вы: `docker login` к реестру —
# заранее.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

tag=""
registry=""
push=false
compose_args=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tag)
      tag=${2:?--tag: нужен тег}
      shift 2
      ;;
    --push)
      registry=${2:?--push: нужен реестр, например registry.example/kitsulan}
      push=true
      shift 2
      ;;
    *)
      compose_args="$compose_args $1"
      shift
      ;;
  esac
done

KITSULAN_COMMIT=$(git rev-parse --short=12 HEAD)
KITSULAN_COMMIT_TIME=$(git show -s --format=%cI HEAD)
if [ -n "$(git status --porcelain)" ]; then KITSULAN_DIRTY=true; else KITSULAN_DIRTY=false; fi
export KITSULAN_COMMIT KITSULAN_COMMIT_TIME KITSULAN_DIRTY

# Версия Kitsunebi (Р299): из его каталога, если KITSUNEBI_SOURCE — путь; из адреса git — только
# коммит ветки (`git ls-remote`). Не вышло — `unknown`.
# Compose разрешает и относительный путь из deploy/.env, и закреплённый URL.
config=$(docker compose -f deploy/compose.yaml config kitsunebi)
source=$(printf '%s\n' "$config" | sed -n 's/^[[:space:]]*context: //p' | head -n 1)
unset config
: "${source:?Compose не вернул контекст сборки Kitsunebi}"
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
  if printf '%s\n' "$ref" | grep -Eq '^[0-9a-f]{40}$'; then
    commit=$(printf '%.12s' "$ref")
  else
    commit=$(git ls-remote "$url" "$ref" 2>/dev/null | head -n 1 | cut -c1-12)
  fi
  if [ -n "$commit" ]; then KITSUNEBI_COMMIT=$commit; fi
fi
export KITSUNEBI_COMMIT KITSUNEBI_COMMIT_TIME KITSUNEBI_DIRTY

# shellcheck disable=SC2086 # аргументы docker compose build — словами, как пришли
docker compose -f deploy/compose.yaml build $compose_args

if [ -z "$tag" ] && [ "$push" = false ]; then exit 0; fi
if [ -z "$tag" ]; then
  tag=$KITSULAN_COMMIT
  if [ "$KITSULAN_DIRTY" = true ]; then tag="$tag-dirty"; fi
fi

# Имена образов Compose — `<проект>-<служба>`.
project=${COMPOSE_PROJECT_NAME:-kitsulan}
edge=$project-edge
if [ -n "${KITSULAN_CLIENT_DIR:-}" ]; then
  docker build -q -t "$project-edge-client" -f deploy/edge/Dockerfile.client \
    --build-context client-dist="$KITSULAN_CLIENT_DIR" --build-arg EDGE_IMAGE="$project-edge" deploy/edge >/dev/null
  edge=$project-edge-client
else
  echo "build.sh: KITSULAN_CLIENT_DIR не задан — край без веб-клиента" >&2
fi

for pair in "postgres:$project-postgres" "core:$project-core" "kitsunebi:$project-kitsunebi" \
  "kitsunebi-peer:$project-kitsunebi-peer" "edge:$edge"; do
  name=kitsulan-${pair%%:*}
  case "$name" in kitsulan-kitsunebi*) name=${name#kitsulan-} ;; esac
  target=${registry:+$registry/}$name:$tag
  docker tag "${pair#*:}" "$target"
  echo "$target"
  if [ "$push" = true ]; then docker push -q "$target" >/dev/null; fi
done
