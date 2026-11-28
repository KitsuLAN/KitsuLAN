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

## Край (Ш7б)

Вход на сервер — служба `edge` (Angie): HTTPS и HTTP/3 на 443, порт 80 — для ACME и перехода на
HTTPS. За ней: `/` — ядро, `/files/` — Kitsunebi, `/livekit/rtc` — сигналинг голоса. Ядро, Kitsunebi
и сигналинг LiveKit открыты только на `127.0.0.1` хоста (Р264) — для администратора и разработки.

```bash
KITSULAN_HOST=chat.example.org docker compose -f deploy/compose.yaml up -d --build
```

**Сертификат** выбирается по `KITSULAN_HOST` (или явно — `KITSULAN_TLS=acme|acme-ip|self`):

| `KITSULAN_HOST` | Сертификат | Нужно |
|---|---|---|
| имя в публичном DNS (`chat.example.org`) | Let's Encrypt (ACME, HTTP-01) | A-запись на сервер, порт 80 открыт снаружи |
| публичный IP без домена (VPS) | Let's Encrypt на IP-адрес, 6 дней, Angie продлевает сам (Р266) | порт 80 открыт снаружи |
| адрес в своей сети или локальное имя (`192.168.1.10`, `box.local`) | свой, создаётся при первом запуске (Р255) | браузер один раз спросит, доверять ли |

Свой сертификат действует 825 дней, его отпечаток край пишет в журнал при каждом запуске:
сверьте его с тем, что показывает браузер. Ещё имена и адреса в него — `KITSULAN_EXTRA_NAMES`
через запятую. Домашний сервер с доменом, но без открытого порта 80 (DNS-01), — позже (Р269).
Сертификаты лежат на томе `edge`: при пересоздании контейнера заново не запрашиваются.

**Голос при закрытом UDP** (Р146): задайте `KITSULAN_TURN_HOST=turn.chat.example.org` и вторую
DNS-запись на тот же сервер. TURN/TLS идёт на 443 рядом с сайтом: край различает их по имени (SNI) и
сам получает сертификат для имени TURN. Без домена TURN/TLS не работает — свой сертификат у TURN
браузеры не примут. TURN/UDP 3478 работает всегда: это и свой STUN (Р267).

**Порты снаружи** (Р264): 80/TCP, 443/TCP и 443/UDP (HTTP/3), 6881/TCP и UDP (пир Kitsunebi),
7881/TCP, 7882/UDP и 3478/UDP (голос).

**Разработка без края:** клиент на `localhost:3000` ходит в ядро напрямую; адреса файлов и
сигналинга тогда задайте явно — `KITSULAN_FILES_URL=http://localhost:4200`,
`KITSULAN_LIVEKIT_PUBLIC_URL=ws://localhost:7880`. На Mac Docker подменяет адрес клиента у
опубликованных портов — край видит шлюз сети Docker; на Linux адрес настоящий.

## Голос (Ш7)

LiveKit пересылает звук и видео мимо ядра; ядро выдаёт токены и знает, кто в каком канале. Ключ LiveKit
ядро создаёт само в общем томе `livekit-keys`.

- **Порты** (Р262, Р267): снаружи открыты **7881/TCP**, **7882/UDP** и **3478/UDP** — медиа, TURN и
  свой STUN. Сигналинг — за краем (`/livekit/rtc`), на хосте — `127.0.0.1:7880`.
- **Адреса:** `KITSULAN_VOICE_NODE_IP` — адрес сервера, по которому клиенты достают медиа (в своей
  сети — адрес в ней, например `192.168.1.10`; по умолчанию `127.0.0.1` — только эта машина);
  адрес сигналинга для клиентов — из адреса сервера (`https://<KITSULAN_HOST>/livekit`).
- **HTTPS** (Р255): микрофон браузер даёт только защищённой странице, а страница на HTTPS не ходит к
  серверу по `http://` — поэтому голос, файлы и шлюз идут через край.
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
