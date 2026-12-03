#!/bin/sh
# Запуск LiveKit голосового узла (Р341): конфиг из окружения, которое пишет deploy/voice-node/setup.sh.
#
# Ключ и секрет узла — в файле с правами 0600 (их требует LiveKit), не в строке запуска. Вебхуки —
# ядру сервера KitsuLAN (`/livekit/webhook`), подписаны ключом узла. TURN/UDP — всегда: это и свой
# STUN; при частном адресе узла ретрансляция на него разрешается явно. TURN/TLS — если задан
# KITSULAN_TURN_HOST: TLS снимает край узла, сюда приходит TCP с PROXY v2.
set -eu

NODE_IP="$KITSULAN_VOICE_NODE_IP"
TCP_PORT="${KITSULAN_RTC_TCP_PORT:-7881}"
UDP_PORT="${KITSULAN_RTC_UDP_PORT:-7882}"
TURN_PORT="${KITSULAN_TURN_UDP_PORT:-3478}"
TURN_HOST="${KITSULAN_TURN_HOST:-}"
TLS_MODE="${KITSULAN_TLS:-auto}"

keys=/tmp/kitsulan-keys.yaml
(umask 077 && printf '%s: %s\n' "$KITSULAN_NODE_KEY" "$KITSULAN_NODE_SECRET" >"$keys")

config="port: 7880
key_file: $keys

rtc:
  tcp_port: $TCP_PORT
  udp_port: $UDP_PORT
  use_external_ip: false

webhook:
  api_key: $KITSULAN_NODE_KEY
  urls:
    - ${KITSULAN_CORE_URL%/}/livekit/webhook

room:
  auto_create: true
  empty_timeout: 300
  departure_timeout: 20

logging:
  level: info

turn:
  enabled: true
  udp_port: $TURN_PORT
  relay_range_start: 30000
  relay_range_end: 30099"

case "$NODE_IP" in
  10.* | 127.* | 192.168.* | 172.1[6-9].* | 172.2[0-9].* | 172.3[0-1].* | 100.6[4-9].* | 100.[7-9][0-9].* | 100.1[01][0-9].* | 100.12[0-7].*)
    config="$config
  allow_restricted_peer_cidrs:
    - $NODE_IP/32"
    ;;
esac

if [ -n "$TURN_HOST" ] && [ "$TLS_MODE" != self ]; then
  network=$(ip -o -f inet addr show eth0 | awk '{print $4}')
  config="$config
  domain: $TURN_HOST
  tls_port: 5349
  external_tls: true
  proxy_protocol: true
  proxy_protocol_trusted_cidrs:
    - $network"
fi

exec /livekit-server --config-body "$config" --node-ip "$NODE_IP"
