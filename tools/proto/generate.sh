#!/bin/sh
# Генерация кода контракта из proto/kitsulan/*/v1:
#   Elixir     → packages/proto_ex/lib
#   TypeScript → packages/proto-ts/src/gen
#
# Нужны buf, protoc-gen-elixir (mix escript.install hex protobuf)
# и npm-зависимости packages/proto-ts (ставятся сами при первом запуске).
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
PATH="$HOME/.mix/escripts:$PATH"
export PATH
[ -x packages/proto-ts/node_modules/.bin/protoc-gen-es ] || (cd packages/proto-ts && npm ci)
buf generate
