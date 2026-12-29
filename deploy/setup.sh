#!/bin/sh
# Первая настройка сервера (Р339, по образцу generate_config.sh у Stoat): создаёт файл окружения
# Compose `deploy/.env` — имя сервера, адрес голоса, пароли базы и секрет кластера ядра (Р342). Уже заданное не трогает, только
# дописывает недостающее: Postgres берёт пароль, только когда создаёт базу, и новый пароль в файле
# отрезал бы ядро от неё. Секрет подписи и ключ LiveKit ядро создаёт само в своих томах.
#
#   deploy/setup.sh                                   спросить имя и адрес
#   deploy/setup.sh chat.example.org 203.0.113.10     без вопросов: имя, адрес голоса
#   KITSULAN_ENV_FILE=/путь/lan.env deploy/setup.sh   другой файл (второй сервер на машине)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
env_file=${KITSULAN_ENV_FILE:-$root/deploy/.env}
added=""

# Задан ли ключ в файле (строка `КЛЮЧ=…`).
has() {
  [ -f "$env_file" ] && grep -q "^$1=" "$env_file"
}

value() {
  sed -n "s/^$1=//p" "$env_file" | tail -n 1
}

# Дописать ключ с комментарием над ним; файл — только владельцу.
add() {
  if [ ! -f "$env_file" ]; then
    (umask 077 && : >"$env_file")
    printf '# Окружение Compose сервера KitsuLAN (deploy/setup.sh, deploy/README.md).\n' >>"$env_file"
  fi
  printf '\n# %s\n%s=%s\n' "$3" "$1" "$2" >>"$env_file"
  added="$added $1"
}

# 24 случайных байта в шестнадцатеричном виде — как `openssl rand -hex 24` в README.
secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 24
  else
    od -An -N24 -tx1 /dev/urandom | tr -d ' \n'
  fi
}

# Адрес этой машины в её сети: им клиенты достают голос, если сервер не за NAT.
local_ip() {
  if command -v ip >/dev/null 2>&1; then
    ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1
  elif command -v ipconfig >/dev/null 2>&1; then
    ipconfig getifaddr en0 2>/dev/null || true
  fi
}

ask() {
  if [ ! -t 0 ]; then
    echo "setup.sh: нет $1 — передайте аргументом: deploy/setup.sh <имя> <адрес голоса>" >&2
    exit 1
  fi
  printf '%s' "$2" >&2
  [ -n "$3" ] && printf ' [%s]' "$3" >&2
  printf ': ' >&2
  read -r answer
  printf '%s' "${answer:-$3}"
}

# Сначала всё спросить и проверить, потом писать: ошибка не оставит файл наполовину.
new_host=""
if has KITSULAN_HOST; then
  host=$(value KITSULAN_HOST)
else
  host=${1:-}
  [ -n "$host" ] || host=$(ask KITSULAN_HOST "Имя сервера в DNS, публичный IP или адрес в своей сети" "")
  case "$host" in
    "" | *[!a-zA-Z0-9._-]*)
      echo "setup.sh: KITSULAN_HOST — имя или адрес без схемы и порта, получено: '$host'" >&2
      exit 1
      ;;
  esac
  new_host=$host
fi

new_ip=""
if ! has KITSULAN_VOICE_NODE_IP; then
  new_ip=${2:-}
  if [ -z "$new_ip" ]; then
    # Сервер по IP — тот же адрес и для голоса; по имени — спросить, предложив адрес машины в её сети.
    case "$host" in
      *[!0-9.]*)
        new_ip=$(ask KITSULAN_VOICE_NODE_IP "Адрес, по которому клиенты достают голос (за NAT — публичный IP)" "$(local_ip)")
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

[ -z "$new_host" ] ||
  add KITSULAN_HOST "$new_host" "Имя сервера: по нему край получает сертификат, клиенты входят по https://<имя>"
[ -z "$new_ip" ] ||
  add KITSULAN_VOICE_NODE_IP "$new_ip" "Адрес голоса для клиентов (LiveKit): публичный IP или адрес в своей сети"
if ! has KITSULAN_KND1; then
  case "${KITSULAN_KND1:-off}" in
    on|off) add KITSULAN_KND1 "${KITSULAN_KND1:-off}" "Собрать обработчик KND1 (on или off). Генерация включается отдельно в панели файлов" ;;
    *) echo "KITSULAN_KND1 — on или off" >&2; exit 1 ;;
  esac
fi
has KITSULAN_PRIVACY ||
  add KITSULAN_PRIVACY standard "Профиль журналов и выдачи кода настройки: development, standard, strict"
has KITSULAN_ADMIN_ALLOW ||
  add KITSULAN_ADMIN_ALLOW "" "Доступ к /admin: IP и CIDR через запятую. Пусто — только CLI"
has KITSULAN_FRONT_PROXIES ||
  add KITSULAN_FRONT_PROXIES "" "Точные IP внешних HTTPS-прокси, перезаписывающих X-Real-IP. Пусто — прямое подключение"
has KITSULAN_DB_PASSWORD ||
  add KITSULAN_DB_PASSWORD "$(secret)" "Пароль владельца базы: Postgres берёт его при создании базы — не меняйте"
has KITSULAN_DB_APP_PASSWORD ||
  add KITSULAN_DB_APP_PASSWORD "$(secret)" "Пароль рабочей роли ядра (Р314): ядро задаёт его роли при старте"
has KITSULAN_CLUSTER_COOKIE ||
  add KITSULAN_CLUSTER_COOKIE "$(secret)" "Секрет кластера ядра (Р342, deploy/compose.cluster.yaml): только для копий ядра"

if [ -z "$added" ]; then
  echo "$env_file: всё уже задано, ничего не менял"
else
  echo "$env_file: дописано —$added"
  echo "Пароли — только в этом файле; сохраните его копию вне сервера."
fi
