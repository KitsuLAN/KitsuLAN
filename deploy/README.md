# 🐳 Infrastructure & Deployment

Конфигурации для запуска проекта в контейнерах.

## Состав
*   **PostgreSQL:** Основная база данных.
*   **Redis:** Брокер сообщений и store для LiveKit.
*   **LiveKit Server:** SFU сервер для аудио/видео.
*   **MinIO:** S3-совместимое хранилище файлов (локально).

## Команды
```bash
# Запустить всё в фоне
docker compose up -d

# Смотреть логи
docker compose logs -f

# Остановить и удалить контейнеры
docker compose down
```

## Конфиги
*   `livekit.yaml` — Настройки **LiveKit** (порты, ключи).
## Бэкап (Ш6ж)

Служба `backup` — restic по расписанию: база Postgres (`pg_dump`), каталог данных ядра (в нём ключ
сервера — без него восстановленный сервер не подпишет ни одного паспорта) и данные Kitsunebi (индекс
онлайн-бэкапом SQLite и шарды). Большие файлы, которые сервер отпустил в рой, в бэкап не попадают —
их держит рой. Служба выключена, пока не включён профиль `backup` (Р250).

```bash
RESTIC_REPOSITORY=sftp:friend@vps.example:/backups/kitsulan docker compose -f deploy/compose.yaml --profile backup up -d
```

- **Куда:** `RESTIC_REPOSITORY` — всё, что умеет restic (`sftp:`, `rest:`, `s3:`, локальный путь) или
  rclone (`rclone:имя:путь`, конфигурация — файл `BACKUP_RCLONE_CONFIG`). Второй репозиторий —
  `RESTIC_REPOSITORY_2`: после каждого бэкапа туда копируется снимок (например, Яндекс Диск через
  rclone). TeraBox не встроен (Р253).
- **Когда и сколько:** раз в `BACKUP_INTERVAL_HOURS` часов (24), первый — через
  `BACKUP_FIRST_DELAY_MINUTES` минут (5); хранятся `BACKUP_KEEP_DAILY` ежедневных (7),
  `BACKUP_KEEP_WEEKLY` еженедельных (4) и `BACKUP_KEEP_MONTHLY` ежемесячных (6) снимков (Р251).
- **Пароль:** `RESTIC_PASSWORD`; не задан — создаётся при первом запуске, один раз пишется в журнал
  службы и лежит в томе `backup-secrets` (Р252). **Сохраните его вне сервера**: без пароля бэкапы не
  прочитать.
- **Сразу, не дожидаясь расписания:**

  ```bash
  docker compose -f deploy/compose.yaml --profile backup run --rm backup backup.sh
  ```

**Восстановление** — на тот же или новый сервер с тем же `compose.yaml` и тем же репозиторием и
паролем:

```bash
docker compose -f deploy/compose.yaml up -d postgres
docker compose -f deploy/compose.yaml stop core kitsunebi kitsunebi-peer
docker compose -f deploy/compose.yaml --profile backup run --rm backup restore.sh --yes
docker compose -f deploy/compose.yaml up -d
```

`restore.sh` берёт последний снимок (или id снимка первым аргументом), заменяет базу, каталог данных
ядра и данные Kitsunebi. Без `--yes` ничего не трогает.
