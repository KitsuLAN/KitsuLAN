#!/bin/sh
# Декодер кадра шлюза: бинарный Protobuf → JSON (docs/contracts/transport.md).
#
#   decode-frame.sh server [файл]    ServerFrame
#   decode-frame.sh client [файл]    ClientFrame
#
# Без файла читает stdin.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
case "${1:-}" in
  server) type=kitsulan.gateway.v1.ServerFrame ;;
  client) type=kitsulan.gateway.v1.ClientFrame ;;
  *) echo "использование: $0 server|client [файл]" >&2; exit 2 ;;
esac
from=${2:--}
exec buf convert "$root/proto" --type "$type" --from "$from#format=binpb" --to "-#format=json"
