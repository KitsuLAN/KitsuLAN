#!/bin/sh
# Настройка голосового узла KitsuLAN (Р341): код из панели администратора сервера («Голос» →
# «Добавить узел») → файл окружения Compose `deploy/voice-node/.env`. В коде — адрес сервера для
# вебхуков, ключ и секрет LiveKit узла. Новый код (после «Новый код» в панели) заменяет их, имя и
# адрес узла остаются.
#
#   deploy/voice-node/setup.sh <код>                                спросить имя и адрес узла
#   deploy/voice-node/setup.sh <код> voice.example.org 203.0.113.10 без вопросов: имя, адрес медиа
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
env_file=${KITSULAN_ENV_FILE:-$dir/.env}

code=${1:-}
case "$code" in
  klvn1.?*) ;;
  *)
    echo "setup.sh: нужен код настройки узла из панели администратора: deploy/voice-node/setup.sh klvn1.…" >&2
    exit 1
    ;;
esac

# base64url без набивки → JSON.
payload=$(printf '%s' "${code#klvn1.}" | tr '_-' '/+')
case $((${#payload} % 4)) in
  2) payload="$payload==" ;;
  3) payload="$payload=" ;;
esac
json=$(printf '%s' "$payload" | base64 -d 2>/dev/null || printf '%s' "$payload" | base64 -D 2>/dev/null || true)

field() {
  printf '%s' "$json" | sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p"
}

core=$(field core)
key=$(field key)
secret=$(field secret)

case "$core" in http://?* | https://?*) ;; *) core="" ;; esac
case "$key" in node_?*) ;; *) key="" ;; esac
if [ -z "$core" ] || [ -z "$key" ] || [ -z "$secret" ]; then
  echo "setup.sh: код настройки повреждён — скопируйте его из панели целиком" >&2
  exit 1
fi

has() {
  [ -f "$env_file" ] && grep -q "^$1=" "$env_file"
}

value() {
  sed -n "s/^$1=//p" "$env_file" | tail -n 1
}

local_ip() {
  if command -v ip >/dev/null 2>&1; then
    ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1
  elif command -v ipconfig >/dev/null 2>&1; then
    ipconfig getifaddr en0 2>/dev/null || true
  fi
}

ask() {
  if [ ! -t 0 ]; then
    echo "setup.sh: нет $1 — передайте аргументом: deploy/voice-node/setup.sh <код> <имя> <адрес медиа>" >&2
    exit 1
  fi
  printf '%s' "$2" >&2
  [ -n "$3" ] && printf ' [%s]' "$3" >&2
  printf ': ' >&2
  read -r answer
  printf '%s' "${answer:-$3}"
}

# Сначала всё спросить и проверить, потом писать: ошибка не оставит файл наполовину.
if has KITSULAN_HOST; then
  host=$(value KITSULAN_HOST)
  new_host=""
else
  host=${2:-}
  [ -n "$host" ] || host=$(ask KITSULAN_HOST "Имя узла в DNS или его публичный IP" "")
  case "$host" in
    "" | *" "* | */* | *:*)
      echo "setup.sh: KITSULAN_HOST — имя или адрес без схемы и порта, получено: '$host'" >&2
      exit 1
      ;;
  esac
  new_host=$host
fi

new_ip=""
if ! has KITSULAN_VOICE_NODE_IP; then
  new_ip=${3:-}
  if [ -z "$new_ip" ]; then
    case "$host" in
      *[!0-9.]*)
        new_ip=$(ask KITSULAN_VOICE_NODE_IP "Адрес, по которому клиенты достают медиа (за NAT — публичный IP)" "$(local_ip)")
        ;;
      *) new_ip=$host ;;
    esac
  fi
  case "$new_ip" in
    "" | *[!0-9a-fA-F.:]*)
      echo "setup.sh: KITSULAN_VOICE_NODE_IP — IP-адрес, получено: '$new_ip'" >&2
      exit 1
      ;;
  esac
fi

# Файл — только владельцу; ключ узла заменяется целиком.
if [ ! -f "$env_file" ]; then
  (umask 077 && : >"$env_file")
  printf '# Окружение Compose голосового узла KitsuLAN (deploy/voice-node/setup.sh, deploy/README.md).\n' >>"$env_file"
fi
tmp="$env_file.tmp"
(umask 077 && grep -v '^KITSULAN_CORE_URL=\|^KITSULAN_NODE_KEY=\|^KITSULAN_NODE_SECRET=\|^# Сервер KitsuLAN и ключ узла' "$env_file" |
  awk '{ line[NR] = $0 } END { n = NR; while (n > 0 && line[n] == "") n--; for (i = 1; i <= n; i++) print line[i] }' >"$tmp")
mv "$tmp" "$env_file"

if [ -n "$new_host" ]; then
  printf '\n# Имя или адрес узла: по нему край получает сертификат, его вписывают в панель сервера\nKITSULAN_HOST=%s\n' "$new_host" >>"$env_file"
fi
if [ -n "$new_ip" ]; then
  printf '\n# Адрес медиа для клиентов (LiveKit): публичный IP или адрес в своей сети\nKITSULAN_VOICE_NODE_IP=%s\n' "$new_ip" >>"$env_file"
fi
printf '\n# Сервер KitsuLAN и ключ узла (код настройки из панели): секрет — только в этом файле\nKITSULAN_CORE_URL=%s\nKITSULAN_NODE_KEY=%s\nKITSULAN_NODE_SECRET=%s\n' \
  "$core" "$key" "$secret" >>"$env_file"

echo "$env_file: узел настроен для сервера $core"
echo "Запуск: docker compose -f deploy/voice-node/compose.yaml up -d"
echo "В панели сервера адрес узла: https://$host"
