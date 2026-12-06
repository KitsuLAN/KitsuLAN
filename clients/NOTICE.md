# Происхождение кода клиента

Клиент KitsuLAN (`clients/desktop`) и пакеты `clients/packages/*` основаны на клиенте
[Fluxer](https://github.com/fluxerapp/fluxer) — `fluxer_app` и `packages/*` на коммите
`99c155e35dae71810de02e044bc0975c861f3af0` (02.12.2026; импорт — с `58062ed2e5fc57f3a9754748874d365b23690148`).

Обновление с upstream — трёхсторонним наложением, без слияния веток: дифф Fluxer между прежней и
новой базой с путями `fluxer_app/` → `clients/desktop/`, `packages/X` → `clients/packages/X`
накладывается `git apply --3way` (база есть в истории: импорт перенёс файлы байт в байт). Правки
файлов, которые KitsuLAN вырезал (премиум, подарки, каталог серверов, свой мастер настройки), не
возвращаются; конфликты решаются со швами `// KitsuLAN:`. Каталоги `.po` сливаются по записям, а
не по строкам: запись, которую KitsuLAN не менял, берётся у Fluxer; новые записи — только те, что
использует код KitsuLAN; новые без перевода переводятся и проверяются `lingui compile --strict`.

Copyright © Fluxer Platform AB и участники Fluxer. Код распространяется под GNU Affero General
Public License версии 3 или более поздней (`LICENSE`); изменения KitsuLAN — под той же лицензией.

## Что взято без изменений и что вырезано при переносе

- `fluxer_app` → `clients/desktop`, без сгенерированных файлов. WASM-крейты `rust/libfluxcore` и
  `rust/libfluxwebp` в коммите импорта не было — они перенесены следом, без изменений.
- Из 44 языков оставлены `en-US` (исходный) и `ru`.
- `packages/{constants,date_utils,desktop_ipc,geo_utils,instance_bootstrap,limits,number_utils,
  record_utils,schema,snowflake,voice_engine_v2,fonts}` → `clients/packages/*`; из шрифтов убраны
  японский, китайский и корейский наборы.
- `packages/markdown_parser` (Markdown-парсер на Rust, собирается в WASM) — следом за импортом.
- `tsconfigs` → `clients/tsconfigs`; часть `pnpm-workspace.yaml` (каталог версий,
  переопределения) и патчи зависимостей клиента из `patches/` → `clients/`.
- Сборка WASM — `tools/ci/src/app_wasm.rs` и часть `tools/ci/src/common.rs` →
  `clients/tools/wasm_build`, без изменений; профили Cargo — из `Cargo.toml` Fluxer.

- Хуки ввода для push-to-talk вне фокуса (Ш7в): `fluxer_desktop/native/macos-input-hook` и часть
  `mac-tcc` → `clients/native/macos-input-hook`, `fluxer_desktop/native/windows-input-hook` →
  `clients/native/windows-input-hook` — на том же коммите; без обвязки napi (события — в обработчик
  Rust), остальное без изменений.

Все правки KitsuLAN — в истории git после коммита импорта.

## Сквозное шифрование звонков (Ш7д)

`e2e/` (крейт `kitsulan-e2e`) — перенос на Rust той части tde2e из
[tdlib](https://github.com/tdlib/td) (коммит `d18edaa2992e9caf2968d44b5fb8bec52ebd1e66`,
01.12.2026), которая нужна групповым звонкам Telegram, совместимый с C++ байт в байт. Copyright ©
Aliaksei Levin, Arseny Smirnov 2014–2026, Boost Software License 1.0 — её текст лежит рядом,
`e2e/LICENSE_1_0.txt`; перенос распространяется под AGPL-3.0-or-later. Откуда что взято:

- `td/e2e/Keys.*`, `tdutils/td/utils/Ed25519.*` → `src/keys.rs`, `src/field.rs` (общий секрет
  X25519 из ключей Ed25519); `tdutils/td/utils/crypto.*` → `src/crypto.rs`;
  `tl_storers.h`, `tl_parsers.h`, `tl_helpers.h`, `td/tl/tl_object_*.h` → `src/tl.rs`.
- `td/e2e/MessageEncryption.*` → `src/message_encryption.rs`; `td/e2e/BitString.*`, `Trie.*` →
  `src/bitstring.rs`, `src/trie.rs` (без снимков и сетевых доказательств).
- `td/e2e/Blockchain.*`, схема `td/generate/scheme/e2e_api.tl` и код, который по ней генерирует
  tdlib, → `src/blockchain.rs`; `td/e2e/Call.*` и звонковая часть `td/e2e/e2e_api.*` →
  `src/call.rs`; `td/e2e/e2e_errors.h` → `src/error.rs`.
- `Mnemonic::generate_verification_words` и `td/e2e/bip39.cpp` → `src/mnemonic.rs`, `src/bip39.rs`;
  `get_emoji_fingerprints` из `td/telegram/misc.cpp` → `src/emoji.rs`; `ServerBlockchain` из
  `td/e2e/TestBlockchain.*` → `src/server.rs`.
- Тесты: `tde2e/test/EncryptionTestVectors.h`, `encryption.cpp`, `blockchain.cpp` и звонковые
  тесты `e2e.cpp` → `tests/`. `interop/harness.cpp` связывается с самим tde2e и сверяет обе
  реализации (`interop/README.md`).

Своё поверх переноса (Р366) — постквантовая раздача ключа звонка: `src/kem.rs` и участник с ключом
ML-KEM-768 и общий ключ с шифртекстами ML-KEM в `src/blockchain.rs` и `src/call.rs`. Такие блоки
tde2e не разберёт; классические группы остаются байт в байт как у C++. ML-KEM и SHA3 — крейты
libcrux (Cryspen, Apache-2.0).

## Сторонние ресурсы

- Шрифты — изменённые версии IBM Plex и Noto Sans Bengali, SIL Open Font License 1.1:
  `packages/fonts/NOTICE.md`.
- Эмодзи — Twemoji, CC-BY 4.0: `desktop/src/media/images/emoji-sprites/NOTICE.md`.
- `desktop/src/media/images/neko.png` — oneko.js, MIT: `neko.png.license`.
