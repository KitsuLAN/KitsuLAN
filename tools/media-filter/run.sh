#!/bin/sh
set -eu
cd "$(dirname "$0")"
docker build -t kitsulan-media-bench:local . >&2
for model in MobileNetV2 InceptionV3; do
  docker run --rm --init --entrypoint node --network none --read-only --tmpfs /tmp:rw,noexec,nosuid,size=16m --cpus=1 --memory=1g --memory-swap=1g \
    --cap-drop=ALL --security-opt=no-new-privileges --pids-limit=64 \
    -v "$PWD/bench.mjs:/bench/bench.mjs:ro" kitsulan-media-bench:local bench.mjs "$model" "${1:-30}"
done
