#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Сборка interop/harness против уже собранного tde2e (см. README.md).
#   TD_SRC   — копия исходников tdlib, где генератор TL уже записал td/generate/auto;
#   TD_BUILD — каталог сборки CMake с tde2e/libtde2e.a и tdutils/libtdutils.a;
#   OUT      — куда положить бинарник (по умолчанию $TD_BUILD/kitsulan-e2e-harness).
set -eu
: "${TD_SRC:?укажите TD_SRC}"
: "${TD_BUILD:?укажите TD_BUILD}"
OUT="${OUT:-$TD_BUILD/kitsulan-e2e-harness}"
OPENSSL_PREFIX="${OPENSSL_PREFIX:-$(brew --prefix openssl@3 2>/dev/null || echo /usr)}"
HERE="$(cd "$(dirname "$0")" && pwd)"

${CXX:-c++} -std=c++17 -O1 -w \
  -I"$TD_SRC" -I"$TD_SRC/tde2e" -I"$TD_SRC/tdutils" -I"$TD_BUILD/tdutils" -I"$TD_SRC/td/generate/auto" \
  "$HERE/harness.cpp" "$TD_SRC/td/telegram/misc.cpp" \
  "$TD_BUILD/tde2e/libtde2e.a" "$TD_BUILD/tdutils/libtdutils.a" \
  -L"$OPENSSL_PREFIX/lib" -lcrypto -lz \
  -o "$OUT"
echo "$OUT"
