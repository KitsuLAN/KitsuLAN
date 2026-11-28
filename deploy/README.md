# Развёртывание KitsuLAN

Сервер одной командой (`docs/REWORK_PLAN.md`, Ш9 — упаковка):

```bash
docker compose -f deploy/compose.yaml up -d --build
curl http://localhost:4000/health
```

## Состав

- **postgres** — база ядра.
- **core** — ядро (Elixir): вход, сообщества, сообщения, шлюз; раздаёт и клиент.
- **kitsunebi** и **kitsunebi-peer** — хранилище вложений и его пир в рое (Ш6, порт пира 6881 TCP и
  UDP — Р244).
- **livekit** — голос (Ш7): один узел, без Redis.
- **backup** — бэкап через restic, выключен, пока не включён профиль `backup` (Ш6ж).

Прототип на Go (тег `prototype-go`) — `compose.prototype-go.yml` и `livekit.prototype-go.yaml`: там
Redis, MinIO и LiveKit со старым ключом.

## Голос (Ш7)

LiveKit пересылает звук и видео мимо ядра; ядро выдаёт токены и знает, кто в каком канале. Ключ LiveKit
ядро создаёт само в общем томе `livekit-keys`.

- **Порты** (Р262): снаружи должны быть открыты **7881/TCP** и **7882/UDP** — медиа идёт по ним.
  Сигналинг — 7880 (`KITSULAN_LIVEKIT_PORT`); с краем Angie (Ш7б) он уйдёт за 443.
- **Адреса:** `KITSULAN_VOICE_NODE_IP` — адрес сервера, по которому клиенты достают медиа (в своей
  сети — адрес в ней, например `192.168.1.10`; по умолчанию `127.0.0.1` — только эта машина);
  `KITSULAN_LIVEKIT_PUBLIC_URL` — адрес сигналинга для клиентов (`ws://192.168.1.10:7880`).
- **HTTPS** (Р255): микрофон браузер даёт только защищённой странице — `https://` или `localhost`.
  Пока у сервера нет HTTPS (край Angie — Ш7б), из браузера говорят только на машине сервера;
  с других машин — после Ш7б или из приложения.
- **Пределы** (Р261): `KITSULAN_VOICE_MAX_PARTICIPANTS` — сколько людей в голосе на сервере
  (пусто — без предела), `KITSULAN_VOICE_MAX_BITRATE` — верхний предел битрейта канала, бит/с
  (пусто — 128 000). Предел участников канала и его битрейт задают в настройках канала.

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
