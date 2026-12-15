#!/bin/sh
# Запуск края KitsuLAN (Ш7б): режим сертификата по адресу сервера, конфиг Angie из angie.conf.in.
#
#   KITSULAN_EDGE_ROLE      core (по умолчанию) — край сервера KitsuLAN; voice-node — край голосового
#                           узла друга (Р341, deploy/voice-node): всё — к LiveKit, конфиг voice-node.conf.in
#   KITSULAN_HOST           имя или адрес сервера (по умолчанию localhost)
#   KITSULAN_TLS            auto (по умолчанию) | acme | acme-ip | self | split | off — без TLS, маршрутизатор за
#                           Ingress Kubernetes (Р344, router.conf.in): HTTP на KITSULAN_EDGE_PORT (8080)
#   split — TLS сайта у внешнего Angie, TURN с PROXY v2 на TCP 9443.
#   KITSULAN_TURN_HOST      имя TURN (вторая DNS-запись) — TURN/TLS на 443; пусто — без него (Р146)
#   KITSULAN_ACME_DIRECTORY каталог ACME (по умолчанию Let's Encrypt)
#   KITSULAN_ACME_EMAIL     почта для ACME (необязательно)
#   KITSULAN_EXTRA_NAMES    ещё имена и адреса в свой сертификат, через запятую
#   KITSULAN_VOICE_NODE_IP  адрес сервера для медиа — тоже в свой сертификат
#   KITSULAN_EDGE_CORE      адрес ядра (core:4000), KITSULAN_EDGE_KITSUNEBI — Kitsunebi (kitsunebi:4200),
#   KITSULAN_EDGE_LIVEKIT   LiveKit (livekit:7880; off — без LiveKit, сигналинг — 404)
#   KITSULAN_EDGE_RESOLVER  DNS для имён служб (по умолчанию — первый из /etc/resolv.conf)
#   KITSULAN_EDGE_TRUSTED   off: сети, чьему X-Forwarded-For верить, через запятую (по умолчанию частные)
#
# auto: имя в публичном DNS — ACME (HTTP-01, Р255); публичный IP — ACME на IP-адрес (Р266); частный
# адрес или локальное имя (`.local`, `.lan`, без точки…) — свой сертификат, созданный при первом
# запуске: браузер один раз спросит, доверять ли ему.
set -eu

HOST="${KITSULAN_HOST:-localhost}"
MODE="${KITSULAN_TLS:-auto}"
TURN_HOST="${KITSULAN_TURN_HOST:-}"
DIRECTORY="${KITSULAN_ACME_DIRECTORY:-https://acme-v02.api.letsencrypt.org/directory}"
EMAIL="${KITSULAN_ACME_EMAIL:-}"
STATE=/var/lib/angie
case "${KITSULAN_EDGE_ROLE:-core}" in
  core) TEMPLATE=/etc/kitsulan-edge/angie.conf.in ;;
  voice-node) TEMPLATE=/etc/kitsulan-edge/voice-node.conf.in ;;
  *)
    echo "kitsulan-edge: KITSULAN_EDGE_ROLE — core или voice-node, получено: $KITSULAN_EDGE_ROLE" >&2
    exit 1
    ;;
esac
CONFIG=/etc/angie/angie.conf

log() { echo "kitsulan-edge: $*" >&2; }

apply_privacy() {
  case "${KITSULAN_PRIVACY:-standard}" in
    standard) ;;
    strict) sed -i 's|access_log /dev/stdout edge;|access_log off;|' "$CONFIG" ;;
    development) sed -i 's|\[\$time_local\]|$remote_addr [$time_local]|' "$CONFIG" ;;
    *) log "неизвестный профиль KITSULAN_PRIVACY"; exit 1 ;;
  esac
}

is_ip() {
  case "$1" in
    *:*) return 0 ;;
  esac
  echo "$1" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'
}

private_ip() {
  case "$1" in
    10.* | 127.* | 192.168.* | 169.254.* | ::1 | fc* | fd* | fe80*) return 0 ;;
    172.1[6-9].* | 172.2[0-9].* | 172.3[0-1].*) return 0 ;;
    100.6[4-9].* | 100.[7-9][0-9].* | 100.1[01][0-9].* | 100.12[0-7].*) return 0 ;;
  esac
  return 1
}

local_name() {
  case "$1" in
    localhost | *.local | *.lan | *.home | *.internal | *.localhost | *.home.arpa) return 0 ;;
    *.*) return 1 ;;
  esac
  return 0
}

if [ "$MODE" = auto ]; then
  if is_ip "$HOST"; then
    if private_ip "$HOST"; then MODE=self; else MODE=acme-ip; fi
  elif local_name "$HOST"; then
    MODE=self
  else
    MODE=acme
  fi
fi

case "$MODE" in
  acme | acme-ip | split | self) ;;
  off)
    if [ "${KITSULAN_EDGE_ROLE:-core}" != core ]; then
      log "KITSULAN_TLS=off — только для края сервера (KITSULAN_EDGE_ROLE=core)"
      exit 1
    fi
    TEMPLATE=/etc/kitsulan-edge/router.conf.in
    ;;
  *)
    log "KITSULAN_TLS — auto, acme, acme-ip, split, self или off, получено: $MODE"
    exit 1
    ;;
esac

# В TLS-режиме $remote_addr уже восстановлен из внутреннего PROXY.
# В режиме маршрутизатора его устанавливает realip по правилам Ingress.
write_networks() {
  case "$1" in
    *[!0-9a-fA-F:.,/]*) log "ожидаются IP или CIDR через запятую"; exit 1 ;;
  esac
  for net in $(echo "$1" | tr ',' ' '); do
    case "$net" in
      */0*) log "нулевая маска запрещена"; exit 1 ;;
    esac
    printf '    %s 1;\n' "$net"
  done
}

{
  echo 'geo $remote_addr $front_proxy { default 0;'
  write_networks "${KITSULAN_FRONT_PROXIES:-}"
  echo '}'
  echo 'map $front_proxy $edge_client { 0 $remote_addr; 1 $http_x_real_ip; }'
  echo 'geo $edge_client $admin_network { default 0;'
  write_networks "${KITSULAN_ADMIN_ALLOW:-}"
  echo '}'
  # При заданном внешнем прокси прямой доступ к VM закрыт даже для адреса из списка.
  if [ -n "${KITSULAN_FRONT_PROXIES:-}" ]; then
    echo 'map "$front_proxy:$admin_network" $admin_allowed { default 0; "1:1" 1; }'
  else
    echo 'map $admin_network $admin_allowed { default 0; 1 1; }'
  fi
} >/etc/angie/kitsulan-access.conf

# --- Службы и DNS ---

RESOLVER="${KITSULAN_EDGE_RESOLVER:-$(awk '$1 == "nameserver" { print $2; exit }' /etc/resolv.conf)}"
case "$RESOLVER" in
  "") RESOLVER=127.0.0.11 ;;
  \[*) ;;
  *:*) RESOLVER="[$RESOLVER]" ;;
esac
CORE="${KITSULAN_EDGE_CORE:-core:4000}"
KITSUNEBI="${KITSULAN_EDGE_KITSUNEBI:-kitsunebi:4200}"
LIVEKIT="${KITSULAN_EDGE_LIVEKIT:-livekit:7880}"
if [ "$LIVEKIT" = off ]; then
  LIVEKIT=127.0.0.1:9
  LIVEKIT_RTC='location /livekit/rtc {\n    return 404;\n}'
else
  LIVEKIT_RTC='location /livekit/rtc {\n    rewrite ^/livekit(/rtc.*)$ $1 break;\n    proxy_pass $livekit;\n    proxy_buffering off;\n    proxy_read_timeout 300s;\n}'
fi

awk -v rtc="$LIVEKIT_RTC" -v mode="$MODE" '
  $0 == "@ADMIN_HOST@" {
    if (mode != "off") print "    if ($host != $server_name) { return 403; }"
    next
  }
  $0 == "@LIVEKIT_RTC@" { print rtc; next }
  { print }
' /etc/kitsulan-edge/routes.conf.in >/etc/angie/kitsulan-routes.conf

# --- Маршрутизатор за Ingress (Р344) ---

if [ "$MODE" = off ]; then
  REAL_IP=""
  for net in $(echo "${KITSULAN_EDGE_TRUSTED:-10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,fc00::/7}" | tr ',' ' '); do
    REAL_IP="$REAL_IP        set_real_ip_from $net;\n"
  done
  awk \
    -v real_ip="$REAL_IP" \
    -v port="${KITSULAN_EDGE_PORT:-8080}" \
    -v resolver="$RESOLVER" \
    -v core="$CORE" \
    -v kitsunebi="$KITSUNEBI" \
    -v livekit="$LIVEKIT" '
    $0 == "@REAL_IP@" { printf "%s", real_ip; next }
    {
      gsub(/@PORT@/, port); gsub(/@RESOLVER@/, resolver); gsub(/@CORE@/, core)
      gsub(/@KITSUNEBI@/, kitsunebi); gsub(/@LIVEKIT@/, livekit); print
    }
  ' "$TEMPLATE" >"$CONFIG"
  log "маршрутизатор за Ingress: порт ${KITSULAN_EDGE_PORT:-8080}, ядро $CORE, Kitsunebi $KITSUNEBI, LiveKit ${KITSULAN_EDGE_LIVEKIT:-$LIVEKIT}"
  apply_privacy
  angie -t -q -c "$CONFIG"
  exec angie -g 'daemon off;' -c "$CONFIG"
fi

# А5. Адрес TCP-клиента восстанавливается только от одного внешнего Angie.
# После realip $realip_remote_addr сохраняет адрес именно TCP-соседа.
: >/etc/angie/kitsulan-sni.conf
if [ "$MODE" = split ]; then
  SNI_PROXY=${KITSULAN_FRONT_PROXIES:-}
  if [ "${KITSULAN_EDGE_ROLE:-core}" != core ] ||
     ! printf '%s\n' "$SNI_PROXY" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
    log "split требует один IPv4 внешнего Angie в KITSULAN_FRONT_PROXIES"
    exit 1
  fi
  if [ -z "$TURN_HOST" ] || is_ip "$TURN_HOST" || [ "$TURN_HOST" = "$HOST" ]; then
    log "split требует отдельное доменное имя KITSULAN_TURN_HOST"
    exit 1
  fi
  cat >/etc/angie/kitsulan-sni.conf <<EOF
map "\$realip_remote_addr:\$ssl_preread_server_name" \$sni_backend {
    default 127.0.0.1:1;
    "$SNI_PROXY:$TURN_HOST" 127.0.0.1:5349;
}
server {
    listen 9443 proxy_protocol;
    set_real_ip_from $SNI_PROXY;
    ssl_preread on;
    proxy_pass \$sni_backend;
    proxy_protocol on;
    proxy_protocol_version 2;
}
EOF
fi

# --- Свой сертификат ---

self_certificate() {
  dir="$STATE/self"
  san="DNS:localhost,IP:127.0.0.1,IP:::1"
  for name in "$HOST" ${KITSULAN_VOICE_NODE_IP:-} $(echo "${KITSULAN_EXTRA_NAMES:-}" | tr ',' ' '); do
    [ -z "$name" ] && continue
    case ",$san," in
      *",DNS:$name,"* | *",IP:$name,"*) continue ;;
    esac
    if is_ip "$name"; then san="$san,IP:$name"; else san="$san,DNS:$name"; fi
  done

  # Набор имён изменился — сертификат новый: браузеры спросят заново.
  if [ ! -s "$dir/cert.pem" ] || [ "$(cat "$dir/san" 2>/dev/null)" != "$san" ]; then
    mkdir -p "$dir"
    # 825 дней — больше Apple не принимает ни у какого сертификата TLS.
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 825 \
      -subj "/CN=$HOST" \
      -addext "subjectAltName=$san" \
      -addext "extendedKeyUsage=serverAuth" \
      -addext "basicConstraints=critical,CA:FALSE" \
      -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>/dev/null
    chmod 600 "$dir/key.pem"
    echo "$san" >"$dir/san"
    log "создан свой сертификат: $san"
  fi
  log "свой сертификат, отпечаток $(openssl x509 -noout -fingerprint -sha256 -in "$dir/cert.pem" | cut -d= -f2)"
}

# --- Части конфига ---

acme_client() {
  line="    acme_client $1 $DIRECTORY"
  [ -n "$EMAIL" ] && line="$line email=$EMAIL"
  [ -n "${2:-}" ] && line="$line $2"
  printf '%s;' "$line"
}

case "$MODE" in
  acme)
    ACME_CLIENTS=$(acme_client web)
    WEB_TLS='        acme web;\n        ssl_certificate $acme_cert_web;\n        ssl_certificate_key $acme_cert_key_web;'
    SERVER_NAME="$HOST"
    ;;
  acme-ip)
    # Сертификат на IP-адрес — профиль shortlived, 6 дней (Р266): продлевать за двое суток.
    ACME_CLIENTS=$(acme_client web "profile=shortlived renew_before_expiry=2d")
    WEB_TLS='        acme web;\n        ssl_certificate $acme_cert_web;\n        ssl_certificate_key $acme_cert_key_web;'
    SERVER_NAME="$HOST"
    ;;
  self | split)
    self_certificate
    ACME_CLIENTS=""
    WEB_TLS="        ssl_certificate $STATE/self/cert.pem;\n        ssl_certificate_key $STATE/self/key.pem;"
    SERVER_NAME="$HOST localhost _"
    ;;
esac

TURN_ROUTE=""
TURN_SERVER=""
if [ -n "$TURN_HOST" ]; then
  if [ "$MODE" = self ] || is_ip "$TURN_HOST"; then
    # Свой сертификат у TURN браузеры отвергнут: TURN/TLS — только с доменом (Р146).
    log "KITSULAN_TURN_HOST пропущен: TURN/TLS нужен домен с ACME"
  else
    ACME_CLIENTS="$ACME_CLIENTS\n$(acme_client turn)"
    if [ "$MODE" != split ]; then TURN_ROUTE="        $TURN_HOST 127.0.0.1:5349;"; fi
    TURN_SERVER='    # TURN/TLS (Р146): TLS снимает край, LiveKit получает TCP с PROXY v2 (`external_tls`).
    map $remote_addr $turn_backend {
        default livekit:5349;
    }

    server {
        listen 127.0.0.1:5349 ssl proxy_protocol;
        server_name '"$TURN_HOST"';
        acme turn;
        ssl_certificate $acme_cert_turn;
        ssl_certificate_key $acme_cert_key_turn;
        ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1:secp384r1;
        set_real_ip_from 127.0.0.1;
        proxy_pass $turn_backend;
        proxy_protocol on;
        proxy_protocol_version 2;
    }'
    TURN_SERVER=$(printf '%s' "$TURN_SERVER" | awk '{printf "%s\\n", $0}')
  fi
fi

awk \
  -v acme="$ACME_CLIENTS" \
  -v tls="$WEB_TLS" \
  -v name="$SERVER_NAME" \
  -v route="$TURN_ROUTE" \
  -v turn="$TURN_SERVER" \
  -v resolver="$RESOLVER" \
  -v core="$CORE" \
  -v kitsunebi="$KITSUNEBI" \
  -v livekit="$LIVEKIT" '
  $0 == "@ACME_CLIENTS@" { print acme; next }
  $0 == "@WEB_TLS@" { print tls; next }
  $0 == "@TURN_ROUTE@" { print route; next }
  $0 == "@TURN_SERVER@" { print turn; next }
  {
    gsub(/@SERVER_NAME@/, name); gsub(/@RESOLVER@/, resolver); gsub(/@CORE@/, core)
    gsub(/@KITSUNEBI@/, kitsunebi); gsub(/@LIVEKIT@/, livekit); print
  }
' "$TEMPLATE" >"$CONFIG"

if [ "$MODE" = split ]; then
  sed -i '/listen .* quic reuseport;/d; /add_header Alt-Svc /d' "$CONFIG"
fi
log "сервер $HOST, сертификат: $MODE${TURN_SERVER:+, TURN/TLS: $TURN_HOST}"
apply_privacy
angie -t -q -c "$CONFIG"
exec angie -g 'daemon off;' -c "$CONFIG"
