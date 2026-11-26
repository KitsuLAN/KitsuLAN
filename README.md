# KitsuLAN 🦊

Децентрализованный LAN-мессенджер.

## 🚀 Быстрый старт

Идёт переработка — план и решения в `docs/REWORK_PLAN.md`.

### Требования
* Docker и Docker Compose
* Для разработки ядра — Elixir 1.20, OTP 29

### Инстанс одной командой
```bash
deploy/build.sh
docker compose -f deploy/compose.yaml up -d
curl http://localhost:4000/health
```
Код первоначальной настройки инстанса — в логе ядра.

### Ядро локально
Postgres — из `deploy/compose.dev.yaml`:
```bash
docker compose -f deploy/compose.yaml -f deploy/compose.dev.yaml up -d postgres
cd services/core
mix setup
mix test
```

### Прототип на Go и клиент Wails
Go-ядро удалено из ветки после Ш4 (Р14) и живёт в теге `prototype-go`. Клиент Wails
(`client/`) берёт код из Go-ядра и собирается только из этого тега; новый клиент на Tauri —
в Ш5. Инфраструктура прототипа (LiveKit, MinIO, Postgres, Redis) —
`deploy/compose.prototype-go.yml`.
```bash
git worktree add ../kitsulan-prototype prototype-go
```
