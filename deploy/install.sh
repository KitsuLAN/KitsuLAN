#!/bin/sh
# Одиночный сервер. Кластер и собственный dist устанавливаются отдельно.
set -eu
cd "$(dirname "$0")/.."
fail() { echo "install.sh: $*" >&2; exit 1; }
compose() { docker compose -f deploy/compose.yaml "$@"; }

[ "$#" -le 2 ] || fail "deploy/install.sh [имя [IP голоса]]"
[ -z "${KITSULAN_ENV_FILE:-}${COMPOSE_ENV_FILES:-}${COMPOSE_FILE:-}" ] ||
  fail "установщик использует только deploy/.env и deploy/compose.yaml"
[ -z "${KITSULAN_CLIENT_DIR:-}${KITSUNEBI_SOURCE:-}${KITSULAN_DB_PASSWORD:-}${KITSULAN_DB_APP_PASSWORD:-}" ] ||
  fail "уберите переопределения клиента, Kitsunebi и паролей БД из окружения"
docker info >/dev/null
compose version >/dev/null
git rev-parse --verify HEAD >/dev/null
if [ -f deploy/.env ]; then
  if grep -Eq '^KITSUNEBI_SOURCE=' deploy/.env ||
     grep '^KITSULAN_CLIENT_DIR=' deploy/.env | grep -Evq '^KITSULAN_CLIENT_DIR=\./web/[0-9a-f]{40}$'; then
    fail "свой клиент или Kitsunebi в deploy/.env — используйте ручную установку"
  fi
  if grep -q '^KITSULAN_CLIENT_DIR=' deploy/.env &&
     ! grep -Fxq "KITSULAN_CLIENT_DIR=./web/$(git rev-parse HEAD)" deploy/.env; then
    fail "установлена другая ревизия. Для обновления со снимком запустите deploy/update.sh"
  fi
fi

# Не генерировать новые пароли поверх существующего тома при утрате .env.
project=$(compose config | sed -n 's/^name: //p')
[ -n "$project" ] || fail "не определено имя проекта Compose"
volumes=$(docker volume ls -q --filter "label=com.docker.compose.project=$project" --filter label=com.docker.compose.volume=postgres)
if [ -n "$volumes" ]; then
  for key in KITSULAN_DB_PASSWORD KITSULAN_DB_APP_PASSWORD KITSULAN_CLUSTER_COOKIE; do
    grep -qs "^$key=." deploy/.env || fail "найден том базы без $key. Восстановите deploy/.env"
  done
fi
deploy/setup.sh "$@"
# Профиль влияет только на первое создание настроек инстанса.
if ! grep -q '^KITSULAN_RESOURCE_PROFILE=' deploy/.env; then
  printf '\nKITSULAN_RESOURCE_PROFILE=alpha\n' >> deploy/.env
fi
chmod 600 deploy/.env
deploy/check-alpha.sh

deploy/build.sh
deploy/web.sh
compose up -d --no-build
# Проверяем ответ встроенного Angie даже при собственном сертификате.
# Проверка цепочки доверия и маршрута извне проводится отдельно.
expected=$(cat "deploy/web/$(git rev-parse HEAD)/kitsulan-build.json")
tries=0
until compose exec -T core curl -fsS http://localhost:4000/readyz >/dev/null 2>&1 &&
      actual=$(compose exec -T core sh -c 'curl -kfsS --max-time 5 --connect-to "$PHX_HOST:443:edge:443" "https://$PHX_HOST/kitsulan-build.json"' 2>/dev/null) &&
      [ "$actual" = "$expected" ]; do
  tries=$((tries+1))
  [ "$tries" -lt 90 ] || fail "сервер не готов за 3 минуты. Проверьте docker compose -f deploy/compose.yaml ps"
  sleep 2
done
echo "KitsuLAN $(git rev-parse --short=12 HEAD) запущен. Перед приглашением проверьте HTTPS и веб-клиент."
echo "Первичная настройка описана в deploy/README.md"
