# Ядро KitsuLAN

Elixir + Phoenix (`docs/REWORK_PLAN.md`, Р1). Контракт — `proto/kitsulan/*/v1`, сгенерированные модули —
пакет `packages/proto_ex` (`tools/proto/generate.sh`).

## Разработка

Postgres из Compose, наружу только на `127.0.0.1`:

```bash
docker compose -f deploy/compose.yaml -f deploy/compose.dev.yaml up -d postgres
```

Дальше из `services/core`:

```bash
mix setup
```

```bash
mix test
```

```bash
mix phx.server
```

Ядро отвечает на `http://localhost:4000/health`: состояние базы и версия сборки (коммит, есть ли
незакоммиченные правки, время сборки).

## Инстанс в Docker

```bash
deploy/build.sh
```

```bash
docker compose -f deploy/compose.yaml up -d
```

Секрет подписи создаётся при первом запуске в томе `core` (`/data/secret_key_base`). Пароль базы —
переменная `KITSULAN_DB_PASSWORD`, порт — `KITSULAN_PORT` (по умолчанию 4000).

Статику инстанса (картинки эмодзи) по умолчанию раздаёт само ядро. Если её раздаёт CDN, его адрес
задаётся переменной `KITSULAN_STATIC_URL` (например, `https://cdn.example`); клиент получает его в
`GetInstanceInfo.static_url`.

## Сторонние материалы

Картинки эмодзи в `priv/static/emoji` — Twemoji 17.0.2 (https://github.com/jdecked/twemoji), лицензия
CC-BY 4.0. Copyright 2014-2021 Twitter, Inc and other contributors, 2022-present Jason Sofonia, Justine
De Caires and other contributors. Текст лицензии и пометка — рядом с картинками (`LICENSE`,
`NOTICE.md`). Набор тот же, из которого собраны данные и спрайты эмодзи клиента; ядро раздаёт его по
`/emoji/<коды>.svg`.
