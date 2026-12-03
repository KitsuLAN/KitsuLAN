# Замеры клиента (Р333)

Бюджет клиента против Discord (§ 8.1 `docs/REWORK_PLAN.md`) и сценарии интерфейса. Итоги —
`docs/REVIEW_client_perf.md`.

- `seed.sh` / `seed.exs` — данные для замеров на стенде fresh через функции ядра.
- `procs.py` — память (`phys_footprint`) и процессор приложения со всеми его процессами (WebKit у
  KitsuLAN.app, помощники Electron у Discord) раз в секунду; итог — JSON.
- `coldstart.py` — запуск приложения и кадры экрана раз в 100–200 мс; момент «канал на экране» ищется по
  кадрам. Нужно разрешение «Запись экрана» у терминала.
- `coldstart-series.sh` — серия: KitsuLAN.app и Discord по `runs` раз (закрыть, 5 с, `coldstart.py`).
- `headless.mjs` — те же сценарии в headless Chrome через CDP: не зависит от того, видно ли окно; для
  сравнений «до/после» (`--css` — вариант стилей, `--compiler on|off` — проба React Compiler в сборке с
  `KITSULAN_REACT_COMPILER=1`). Каждый прогон начинается с низа канала. Вход `bench` — паролем из
  `test-accounts.md`, не печатается.
- Сценарии интерфейса — профилирующая сборка клиента (`KITSULAN_PROFILE=1`): `window.__kitsulanPerf`
  (`runAll`, `idle`, `typing`, `scroll`, `switchChannels`, `members`, `jumps`, `anchor` — прыжки прокрутки) и Ctrl+Alt+Shift+P. В приложении
  Tauri итог пишется в файл `KITSULAN_PERF_OUT` (`open --env KITSULAN_PERF_OUT=… KitsuLAN.app`).

```bash
python3 -I tools/client-bench/procs.py --match KitsuLAN.app/Contents/MacOS/kitsulan-tauri --seconds 300 --label kitsulan
python3 -I tools/client-bench/procs.py --match Discord.app/Contents/MacOS/Discord --seconds 300 --label discord
python3 -I tools/client-bench/coldstart.py --app clients/target/release/bundle/macos/KitsuLAN.app --out <каталог>
node tools/client-bench/headless.mjs --channel /channels/<сообщество>/<канал> --runs 3 --out <итог.json>
```

Профилирующий веб-клиент на стенде fresh (порт 3001, прокси к ядру `:4100`):

```bash
cd clients/desktop && KITSULAN_PROFILE=1 FLUXER_APP_DEV_PORT=3001 KITSULAN_CORE_URL=http://localhost:4100 KITSULAN_FILES_URL=http://localhost:4200 npx -y pnpm@11.27.0 exec rspack serve --mode production
```

Приложение с профилированием — `KITSULAN_PROFILE=1 clients/tauri/build-app.sh` (отдельный `CARGO_TARGET_DIR`,
чтобы не затереть обычное KitsuLAN.app). Разбивка по компонентам — `__kitsulanPerf.breakdown('switchChannels')`.
