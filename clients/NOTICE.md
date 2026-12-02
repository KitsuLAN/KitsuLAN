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

## Сторонние ресурсы

- Шрифты — изменённые версии IBM Plex и Noto Sans Bengali, SIL Open Font License 1.1:
  `packages/fonts/NOTICE.md`.
- Эмодзи — Twemoji, CC-BY 4.0: `desktop/src/media/images/emoji-sprites/NOTICE.md`.
- `desktop/src/media/images/neko.png` — oneko.js, MIT: `neko.png.license`.
