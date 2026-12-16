# KitsuLAN 🦊

Децентрализованный LAN-мессенджер.

## 🚀 Быстрый старт

Идёт переработка — план и решения в `docs/REWORK_PLAN.md`.

### Сервер с веб-клиентом

На отдельной Linux-машине нужны Git, Docker Engine с BuildKit, Buildx и Compose v2.
Из чистого checkout выбранной ревизии запустите

```bash
deploy/install.sh
```

Скрипт спросит имя сервера и IP для голоса, создаст `deploy/.env`, соберёт
сервер и веб-клиент, запустит Compose и проверит готовность. Сохраните
`deploy/.env` вне сервера. Для обновлений используйте `deploy/update.sh`.

[Установка, DNS, порты и создание администратора](deploy/README.md) ·
[Подготовка закрытой альфы](docs/ALPHA_PLAN.md)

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

[Версии и сборки](docs/VERSIONING.md) · [История выпусков](CHANGELOG.md)
