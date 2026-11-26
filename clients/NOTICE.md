# Происхождение кода клиента

Клиент KitsuLAN (`clients/desktop`) и пакеты `clients/packages/*` основаны на клиенте
[Fluxer](https://github.com/fluxerapp/fluxer) — `fluxer_app` и `packages/*` на коммите
`58062ed2e5fc57f3a9754748874d365b23690148`.

Copyright © Fluxer Platform AB и участники Fluxer. Код распространяется под GNU Affero General
Public License версии 3 или более поздней (`LICENSE`); изменения KitsuLAN — под той же лицензией.

## Что взято без изменений и что вырезано при переносе

- `fluxer_app` → `clients/desktop`, без `rust/` (WASM `libfluxcore` и `libfluxwebp`) и без
  сгенерированных файлов.
- Из 44 языков оставлены `en-US` (исходный) и `ru`.
- `packages/{constants,date_utils,desktop_ipc,geo_utils,instance_bootstrap,limits,number_utils,
  record_utils,schema,snowflake,voice_engine_v2,fonts}` → `clients/packages/*`; из шрифтов убраны
  японский, китайский и корейский наборы.
- `tsconfigs` → `clients/tsconfigs`.

Все правки KitsuLAN — в истории git после коммита импорта.

## Сторонние ресурсы

- Шрифты — изменённые версии IBM Plex и Noto Sans Bengali, SIL Open Font License 1.1:
  `packages/fonts/NOTICE.md`.
- Эмодзи — Twemoji, CC-BY 4.0: `desktop/src/media/images/emoji-sprites/NOTICE.md`.
- `desktop/src/media/images/neko.png` — oneko.js, MIT: `neko.png.license`.
