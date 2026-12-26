#!/bin/sh
set -eu
cd "$(dirname "$0")"
docker build -t kitsulan-media-filter:test .
for threshold in 0.85 0.00000001; do
  docker run --rm --init --network none --read-only -v /run/media --tmpfs /tmp:rw,noexec,nosuid,size=32m \
    --cpus=1 --memory=1g --pids-limit=64 --cap-drop=ALL --security-opt=no-new-privileges \
    -v "$PWD/test.mjs:/bench/test.mjs:ro" -e MEDIA_THRESHOLD="$threshold" \
    --entrypoint node kitsulan-media-filter:test test.mjs
done
