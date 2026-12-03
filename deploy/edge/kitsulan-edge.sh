#!/bin/sh
# Запуск края KitsuLAN (Ш7б): режим сертификата по адресу сервера, конфиг Angie из angie.conf.in.
#
#   KITSULAN_EDGE_ROLE      core (по умолчанию) — край сервера KitsuLAN; voice-node — край голосового
#                           узла друга (Р341, deploy/voice-node): всё — к LiveKit, конфиг voice-node.conf.in
#   KITSULAN_HOST           имя или адрес сервера (по умолчанию localhost)
#   KITSULAN_TLS            auto (по умолчанию) | acme | acme-ip | self
#   KITSULAN_TURN_HOST      имя TURN (вторая DNS-запись) — TURN/TLS на 443; пусто — без него (Р146)
#   KITSULAN_ACME_DIRECTORY каталог ACME (по умолчанию Let's Encrypt)
#   KITSULAN_ACME_EMAIL     почта для ACME (необязательно)
#   KITSULAN_EXTRA_NAMES    ещё имена и адреса в свой сертификат, через запятую
#   KITSULAN_VOICE_NODE_IP  адрес сервера для медиа — тоже в свой сертификат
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
  acme | acme-ip | self) ;;
  *)
    log "KITSULAN_TLS — auto, acme, acme-ip или self, получено: $MODE"
    exit 1
    ;;
esac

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
  self)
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
    TURN_ROUTE="        $TURN_HOST 127.0.0.1:5349;"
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
  -v turn="$TURN_SERVER" '
  $0 == "@ACME_CLIENTS@" { print acme; next }
  $0 == "@WEB_TLS@" { print tls; next }
  $0 == "@TURN_ROUTE@" { print route; next }
  $0 == "@TURN_SERVER@" { print turn; next }
  { gsub(/@SERVER_NAME@/, name); print }
' "$TEMPLATE" >"$CONFIG"

log "сервер $HOST, сертификат: $MODE${TURN_ROUTE:+, TURN/TLS: $TURN_HOST}"
angie -t -q -c "$CONFIG"
exec angie -g 'daemon off;' -c "$CONFIG"
