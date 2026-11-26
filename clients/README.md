# Клиент KitsuLAN

Веб-клиент и (с Ш5.5) оболочка Tauri. Основа — клиент Fluxer (`NOTICE.md`), план — `docs/REWORK_PLAN.md`, разбор —
`docs/REVIEW_fluxer_client.md`.

## Что нужно

- Node.js 26 и pnpm 11 — `npx -y pnpm@11.27.0` работает без установки.
- Rust через rustup: версию и цель wasm32 задаёт `rust-toolchain.toml`.
  ```bash
  brew install rustup && rustup-init -y --no-modify-path --default-toolchain none
  ```
- LLVM с wasm32 — clang из Xcode под wasm не собирает:
  ```bash
  brew install llvm
  ```
- wasm-bindgen-cli той же версии, что в крейтах:
  ```bash
  cargo install wasm-bindgen-cli --version 0.2.128 --locked
  ```

## Сборка

```bash
pnpm install
pnpm --filter kitsulan_desktop build
```

`codegen` (входит в `build` и `dev`) собирает WASM-крейты (`desktop/scripts/build-wasm.sh`), цвета, раскладку
сообщений, переменные тем и переводы.

## Ядро клиента

`core/` — ядро клиента KitsuLAN на Rust (Р64, Р65): шлюз сессии, синхронизация каналов по `pts`, позже — кеш и
несколько инстансов. Логика — машина состояний без ввода-вывода (`core/src/gateway.rs`), вокруг неё — драйвер
браузера (`core/src/wasm.rs`); в оболочке Tauri будет нативный. Типы Protobuf строятся из `proto/` в
`core/build.rs`. Проверка без сети:

```bash
cargo test -p kitsulan-client-core
```

В браузер ядро попадает той же сборкой WASM (`desktop/pkgs/kitsulan_client_core`).
