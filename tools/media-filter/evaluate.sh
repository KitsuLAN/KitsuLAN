#!/bin/sh
set -eu
samples=$(cd "${1:?expected folder containing safe/ and sensitive/}" && pwd -P)
for category in safe sensitive; do
  test -d "$samples/$category" && test ! -L "$samples/$category" || exit 1
done
cd "$(dirname "$0")"
docker build -t kitsulan-media-filter:evaluate . >&2
docker run --rm --init --network none --read-only --tmpfs /tmp:rw,noexec,nosuid,size=32m \
  --cpus=1 --memory=1g --pids-limit=64 --cap-drop=ALL --security-opt=no-new-privileges \
  -v "$samples/safe:/samples/safe:ro" -v "$samples/sensitive:/samples/sensitive:ro" \
  -v "$PWD/metrics.mjs:/bench/metrics.mjs:ro" -v "$PWD/evaluate.mjs:/bench/evaluate.mjs:ro" -e THRESHOLDS="${THRESHOLDS:-}" \
  --entrypoint node kitsulan-media-filter:evaluate evaluate.mjs
