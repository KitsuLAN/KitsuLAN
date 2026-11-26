#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# WASM-крейты клиента — Markdown-парсер, libfluxcore и libfluxwebp сборщиком Fluxer и ядро клиента
# KitsuLAN (clients/core) — clients/tools/wasm_build. Нужны rustup (версию и wasm32 задаёт clients/rust-toolchain.toml),
# LLVM с wasm32 (`brew install llvm`) и wasm-bindgen-cli 0.2.128 — clients/README.md.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)

# rustup из Homebrew — keg-only, wasm-bindgen — в ~/.cargo/bin: профиль оболочки не трогаем.
for dir in /opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin "$HOME/.cargo/bin"; do
	[ -d "$dir" ] && PATH="$dir:$PATH"
done
export PATH

command -v cargo >/dev/null 2>&1 || {
	echo "Нужен Rust (rustup) — см. clients/README.md" >&2
	exit 1
}

cd "$here/.."
cargo run --quiet -p kitsulan-wasm-build -- --app-dir "$here"
