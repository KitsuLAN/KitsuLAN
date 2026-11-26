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
