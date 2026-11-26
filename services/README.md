# Сервисы KitsuLAN

* **core/** (Elixir, Phoenix) — ядро инстанса: личность и вход, гильдии, сообщения, шлюз
  WebSocket, присутствие, личные каналы. Контракт — `proto/kitsulan/*/v1`, план —
  `docs/REWORK_PLAN.md`.

Прототип на Go — в теге `prototype-go`.

## Запуск

```bash
deploy/build.sh
docker compose -f deploy/compose.yaml up -d
```

Локально, с Postgres из `deploy/compose.dev.yaml`:

```bash
cd core
mix setup
mix phx.server
```
