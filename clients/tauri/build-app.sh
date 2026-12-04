#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Приложение KitsuLAN с клиентом внутри (Р330): веб-сборка клиента без карт исходников, затем
# `cargo tauri build` — `KitsuLAN.app` в clients/target/release/bundle/macos. Адрес сервера человек
# вводит при первом запуске. Нужны rustup, LLVM с wasm32 и wasm-bindgen-cli (clients/README.md),
# tauri-cli 2.12.6 (`cargo install tauri-cli --version =2.12.6 --locked`) и pnpm 11.
set -eu
here=$(cd "$(dirname "$0")" && pwd)

# rustup из Homebrew — keg-only, cargo-tauri и wasm-bindgen — в ~/.cargo/bin: профиль оболочки не трогаем.
for dir in /opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin "$HOME/.cargo/bin"; do
	[ -d "$dir" ] && PATH="$dir:$PATH"
done
export PATH

if command -v pnpm >/dev/null 2>&1; then
	pnpm=pnpm
else
	pnpm="npx -y pnpm@11.27.0"
fi

cd "$here/../desktop"
# Без сжатых копий `.br` и `.gz` для края: Tauri встраивает каталог сборки целиком и сжимает его сам.
KITSULAN_NO_SOURCE_MAPS=1 KITSULAN_NO_PRECOMPRESS=1 $pnpm build

cd "$here"
cargo tauri build
