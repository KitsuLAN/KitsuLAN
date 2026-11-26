#!/bin/sh
# Проверка контракта (Ш0):
#   1. buf lint;
#   2. генерация Elixir и TypeScript;
#   3. сгенерированный код компилируется (tsc, mix compile без предупреждений);
#   4. кадры из testdata проходят круг JSON → бинарь → декодер без потерь;
#   5. кадр, который закодировал Elixir, читает декодер (совместимость на проводе,
#      включая fixed64 на пределе Snowflake и uint64 на пределе pts).
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "== buf lint"
(cd proto && buf lint)

echo "== генерация"
tools/proto/generate.sh

echo "== TypeScript"
(cd packages/proto-ts && npm run --silent check)

echo "== Elixir"
(cd packages/proto_ex && mix deps.get >/dev/null && mix compile)

echo "== круг через декодер"
for f in tools/proto/testdata/*.json; do
  name=$(basename "$f" .json)
  case "$name" in
    server_*) side=server; type=ServerFrame ;;
    client_*) side=client; type=ClientFrame ;;
    *) echo "неизвестная сторона кадра: $name" >&2; exit 1 ;;
  esac
  buf convert proto --type "kitsulan.gateway.v1.$type" --from "$f" --to "$tmp/$name.binpb"
  tools/proto/decode-frame.sh "$side" "$tmp/$name.binpb" > "$tmp/$name.json"
  python3 -c 'import json, sys
a, b = (json.load(open(p)) for p in sys.argv[1:])
sys.exit(0 if a == b else "расхождение после круга: " + sys.argv[1])' "$f" "$tmp/$name.json"
  echo "   $name ok"
done

echo "== кадр из Elixir"
(cd packages/proto_ex && OUT="$tmp/elixir.binpb" mix run --no-compile --no-start -e '
  alias Kitsulan.Gateway.V1, as: G
  alias Kitsulan.Message.V1, as: M
  message = %M.Message{message_id: 9_223_372_036_854_775_807, content: "Проверка"}
  created = %G.MessageCreated{message: message, pts: 18_446_744_073_709_551_615}
  frame = %G.ServerFrame{seq: 3, kind: {:event, %G.Event{kind: {:message_created, created}}}}
  File.write!(System.fetch_env!("OUT"), G.ServerFrame.encode(frame))
')
tools/proto/decode-frame.sh server "$tmp/elixir.binpb" > "$tmp/elixir.json"
python3 -c 'import json, sys
m = json.load(open(sys.argv[1]))
msg = m["event"]["messageCreated"]["message"]
assert m["seq"] == "3", m
assert msg["messageId"] == "9223372036854775807", msg
assert msg["content"] == "Проверка", msg
assert m["event"]["messageCreated"]["pts"] == "18446744073709551615", m' "$tmp/elixir.json"
echo "   ok"

echo "== контракт в порядке"
