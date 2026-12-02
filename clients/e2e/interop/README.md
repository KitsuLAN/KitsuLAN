# Сверка kitsulan-e2e с tde2e (C++)

`harness.cpp` связывается с настоящим tde2e из tdlib и проверяет совместимость в обе стороны.
В `cargo test` он не входит: Rust-тесты читают уже записанные фикстуры (`tests/fixtures`).

- `harness gen <файл>` — материал C++: ключи и подписи (из фиксированных зёрен), общие секреты
  (в том числе для «ключей», которые не точки кривой), шифротексты `encrypt_data`, заголовки,
  слова и эмодзи проверки, блоки со значениями, цепочка звонка из четырёх блоков (участники
  100–103) с общими ключами каждого участника, пакеты звонка и рассылки проверки. Тот же сценарий
  с участниками версии 1 (`v1.*`). Результат — `tests/fixtures/cpp_fixtures.txt`; его проверяет
  `tests/interop.rs` (`cpp_material_is_accepted`).
- `harness check <файл>` — проверка материала Rust (`tests/fixtures/rust_material.txt`): tde2e
  принимает блоки с полной проверкой, участники tde2e получают те же общие ключи и слова,
  расшифровывают пакеты, рассылки проверки проходят и серверную цепочку, и участников, `emoji_hash`
  и эмодзи совпадают; детерминированные части (подписи, общие секреты, блоки со значениями)
  совпадают байт в байт.

Формат файлов — строки `имя hex`. Где в tde2e своя случайность (эфемерный ключ, общий ключ звонка,
префикс шифротекста, числа проверки), сравнивается не равенство, а взаимное принятие.

## Сборка

Генератор TL в tdlib пишет код в дерево исходников (`td/generate/auto`), поэтому собирается
копия, а не рабочее дерево tdlib:

```sh
WORK=/tmp/td-e2e          # любой каталог для временных файлов
rsync -a --exclude=.git ~/Projects/Go/td/ "$WORK/td-src/"
cmake -S "$WORK/td-src" -B "$WORK/td-build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DTD_E2E_ONLY=ON -DOPENSSL_ROOT_DIR="$(brew --prefix openssl@3)"
ninja -C "$WORK/td-build" tde2e
TD_SRC="$WORK/td-src" TD_BUILD="$WORK/td-build" clients/e2e/interop/build.sh
```

`build.sh` кладёт бинарник в `$TD_BUILD/kitsulan-e2e-harness` (или в `$OUT`). Нужны OpenSSL 3 и
zlib (на macOS — из Homebrew и SDK).

## Проверка

```sh
H="$WORK/td-build/kitsulan-e2e-harness"
"$H" gen clients/e2e/tests/fixtures/cpp_fixtures.txt     # материал C++
"$H" check clients/e2e/tests/fixtures/rust_material.txt  # материал Rust → «0 failures»
cargo test -p kitsulan-e2e --test interop                # материал C++ → Rust
```

Если изменения ядра меняют материал Rust, тест `rust_material_matches_fixture` падает: файл
пересоздаётся командой `E2E_BLESS=1 cargo test -p kitsulan-e2e --test interop` и снова
проверяется `harness check`.
