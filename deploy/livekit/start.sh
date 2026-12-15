#!/bin/sh
# Запуск LiveKit (Ш7): livekit.yaml плюс TURN, который зависит от окружения (Ш7б).
#
# - TURN/UDP 3478 — всегда (Р267): это и свой STUN, без него LiveKit раздаёт клиентам STUN Google и
#   Twilio. При частном адресе узла ретрансляция на него разрешается явно, иначе LiveKit её запрещает.
# - TURN/TLS — если задан KITSULAN_TURN_HOST (Р146): TLS снимает край, сюда приходит TCP с PROXY v2
#   (`external_tls`, `proxy_protocol`). PROXY принимается только из своей сети Compose — там край.
set -eu

NODE_IP="${KITSULAN_VOICE_NODE_IP:-127.0.0.1}"
TURN_HOST="${KITSULAN_TURN_HOST:-}"
TLS_MODE="${KITSULAN_TLS:-auto}"

turn="
turn:
  enabled: true
  udp_port: 3478
  relay_range_start: 30000
  relay_range_end: 30099"

case "$NODE_IP" in
  10.* | 127.* | 192.168.* | 172.1[6-9].* | 172.2[0-9].* | 172.3[0-1].* | 100.6[4-9].* | 100.[7-9][0-9].* | 100.1[01][0-9].* | 100.12[0-7].*)
    turn="$turn
  allow_restricted_peer_cidrs:
    - $NODE_IP/32"
    ;;
esac

if [ -n "$TURN_HOST" ] && [ "$TLS_MODE" != self ]; then
  network=$(ip -o -f inet addr show eth0 | awk '{print $4}')
  turn="$turn
  domain: $TURN_HOST
  tls_port: 5349
  external_tls: true
  proxy_protocol: true
  proxy_protocol_trusted_cidrs:
    - $network"
fi

case "${KITSULAN_PRIVACY:-standard}" in
  standard) level=warn ;;
  strict) level=error ;;
  development) level=info ;;
  *) echo "неизвестный профиль KITSULAN_PRIVACY" >&2; exit 1 ;;
esac
exec /livekit-server --config-body "$(sed "s/^  level: warn$/  level: $level/" /etc/livekit.yaml)$turn" --node-ip "$NODE_IP"
