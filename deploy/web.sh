#!/bin/sh
# Собрать клиент из Git в новый каталог. Переключение монтирования — при compose up.
set -eu
cd "$(dirname "$0")/.."
env_file=${KITSULAN_WEB_ENV:-deploy/.env}
python3 -B deploy/versions.py --build >/dev/null
revision=$(git rev-parse HEAD)
build=$(git rev-parse --short=12 HEAD)
dir=deploy/web/$revision

if ! git diff --quiet HEAD -- release.json clients proto packages/proto-ts services/core/priv/static/emoji; then
  echo "web.sh: есть изменения клиента или контракта вне коммита, сборка остановлена" >&2
  exit 1
fi

valid_web() {
  test -s "$1/index.html" && test -s "$1/sw.js" &&
    test -d "$1/assets" && grep -Fq "\"build\":\"$build\"" "$1/kitsulan-build.json"
}

# release.py защищает служебные файлы через umask 077. Статика нужна
# также непривилегированным процессам Angie и ядра внутри контейнеров.
umask 022
mkdir -p deploy/web
stage=$(mktemp -d deploy/web/.build.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
if [ ! -e "$dir" ]; then
  # В контекст не попадут локальные зависимости, секреты и сгенерированные файлы.
  git archive --add-file=deploy/Dockerfile.web HEAD release.json clients packages/proto-ts proto \
    services/core/priv/static/emoji >"$stage/context.tar"
  docker build -f Dockerfile.web --build-arg CLIENT_BUILD="$build" --build-arg KITSULAN_BUILD_NUMBER="$(git rev-list --count HEAD)" \
    --output "type=local,dest=$stage/dist" - < "$stage/context.tar"
  valid_web "$stage/dist" || { echo "web.sh: неполная сборка клиента" >&2; exit 1; }
  # Экспорт BuildKit может оставить корень статики доступным только владельцу.
  chmod 755 "$stage/dist"
  mv "$stage/dist" "$dir"
fi
valid_web "$dir" || { echo "web.sh: повреждена сборка $dir" >&2; exit 1; }

# Секреты остаются доступны только владельцу. Не менять файл при повторном запуске.
if ! grep -Fxq "KITSULAN_CLIENT_DIR=./web/$revision" "$env_file"; then
  umask 077
  sed '/^KITSULAN_CLIENT_DIR=/d' "$env_file" >"$stage/env"
  printf '\nKITSULAN_CLIENT_DIR=./web/%s\n' "$revision" >>"$stage/env"
  mv "$stage/env" "$env_file"
fi
echo "Веб-клиент $build готов"
