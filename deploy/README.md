# Развёртывание KitsuLAN

Сервер — это Compose из нескольких служб (`docs/REWORK_PLAN.md`, Ш9 — упаковка). Коротко:

```bash
deploy/build.sh && docker compose -f deploy/compose.yaml up -d
curl http://localhost:4000/health     # версия, коммит, база
```

`deploy/build.sh` вписывает в образы коммит и признак незакоммиченных правок — их показывает
`/health`.

## С нуля: чистая машина → сервер (Ш9б)

**Нужно:** Linux на x86_64 или arm64, Docker Engine с плагином Compose v2, 2 ГБ памяти (в простое
стек занимает около 450 МиБ, но сборке образов нужно больше), 10 ГБ диска и место под файлы. Для
сертификата Let's Encrypt нужно имя в DNS или публичный IP, а в своей сети хватит адреса. Часы хоста
должны синхронизироваться — раздел «Время» ниже.

1. **Код.** Kitsunebi сборка возьмёт из его репозитория сама (`KITSUNEBI_SOURCE` — свой путь или
   ветка).

   ```bash
   git clone https://github.com/KitsuLAN/KitsuLAN.git kitsulan && cd kitsulan
   ```

2. **Настройки** — файл `deploy/.env`: его читает Compose, в git он не попадает. Пароль базы задайте до
   первого запуска — Postgres берёт его, только когда создаёт базу.

   ```sh
   KITSULAN_HOST=chat.example.org          # имя, публичный IP или адрес в своей сети
   KITSULAN_DB_PASSWORD=…                  # openssl rand -hex 24
   KITSULAN_VOICE_NODE_IP=203.0.113.10     # адрес, по которому клиенты достают голос
   ```

3. **Сборка и запуск.** Первая сборка идёт долго: ядро, Kitsunebi и край собираются из исходников.

   ```bash
   deploy/build.sh
   docker compose -f deploy/compose.yaml up -d
   docker compose -f deploy/compose.yaml ps       # у core — healthy
   curl http://127.0.0.1:4000/readyz              # база пишет, файлы и голос отвечают
   ```

   `/health` говорит, что ядро живо и база читается: по нему Compose ставит `healthy`. `/readyz`
   отвечает 503, если база не принимает запись или не отвечает настроенная служба (Kitsunebi,
   LiveKit), и в теле видно, какая именно. `/readyz` есть только на `127.0.0.1` хоста: каждый вызов
   пишет в базу, поэтому край его наружу не пускает. Поле `clock` в нём — сверка часов (раздел
   «Время»): через 10 с после старта там должно быть `ok`.

4. **Порты** откройте в файрволе и на роутере: 80/TCP, 443/TCP и UDP, 6881/TCP и UDP, 7881/TCP, 7882/UDP,
   3478/UDP («Край» ниже — какой для чего).

5. **Первая настройка.** Пока сервер не настроен, ядро при каждом запуске пишет в журнал новый код
   первоначальной настройки (Р27):

   ```bash
   docker compose -f deploy/compose.yaml logs core | grep "Код первоначальной настройки"
   ```

   В клиенте нажмите «Добавить сервер», введите `https://<KITSULAN_HOST>`, затем код, имя сервера, имя
   и пароль администратора. Если сертификат свой, сверьте отпечаток в браузере с журналом края:
   `docker compose -f deploy/compose.yaml logs edge | grep отпечаток`. Клиент пока — оболочка Tauri
   или клиент разработки из `clients/desktop`: раздача веб-клиента с сервера ждёт решения (П4).

6. **Люди.** По умолчанию на сервер входят по приглашению (Р28): приглашение создаётся в настройках
   сервера в клиенте.

7. **Администрирование** — команда `kitsulan-admin` в контейнере ядра (Р154). Она работает поверх
   `bin/kitsulan rpc` в запущенном ядре, а сетевого входа для неё нет. Каждое изменение попадает в
   журнал инстанса с пометкой «CLI».

   ```bash
   docker compose -f deploy/compose.yaml exec core kitsulan-admin help
   ```

   Команды: `users`, `user`, `deactivate` и `reactivate` (вход закрыт, данные на месте — Р125),
   `sessions-close`, `reset-access` (код восстановления на сутки, его передают человеку — Р12),
   `admin grant|revoke`, `audit`, `status`, `support-bundle` (JSON без секретов и личных данных).
   Настройки — `settings <имя> <значение>`:

   | Настройка | По умолчанию | Что |
   |---|---|---|
   | `device_ttl_days` | 180 | устройство без входа дольше стольких дней отзывается; 0 — без срока; больше 100 устройств у человека не бывает (Р152) |
   | `audit_log_days` | 90 | сколько дней хранится журнал аудита (Р149) |
   | `admin_recovery` | on | можно ли администратору сбрасывать доступ (Р12) |

8. **Бэкап** включите сразу (раздел «Бэкап» ниже) и сохраните его пароль вне сервера.

9. **Обновление.** Миграции базы ядро выполняет само при запуске.

   ```bash
   git pull && deploy/build.sh && docker compose -f deploy/compose.yaml up -d
   ```

## Состав

- **postgres** — база ядра.
- **core** — ядро (Elixir): вход, сообщества, сообщения, шлюз, голосовые токены.
- **edge** — край (Angie): HTTPS, HTTP/3 и сертификаты, вход на сервер снаружи (Ш7б).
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

## Веб-клиент (Р279)

Край раздаёт собранный клиент на `/`: файлы сборки (`/assets/`) — с кешем на год, страницы — без кеша,
неизвестные пути — `index.html` (страницы клиента). Команды (`/rpc`), шлюз, здоровье и эмодзи — ядру.
Клиент берёт адрес сервера из адреса страницы.

```bash
cd clients/desktop && npx pnpm exec rspack build --mode production    # dist/
KITSULAN_CLIENT_DIR=/полный/путь/к/dist docker compose -f deploy/compose.yaml up -d edge
```

`KITSULAN_CLIENT_DIR` не задан — край, как раньше, отдаёт всё ядру. Полная цепочка `pnpm build` сейчас
падает на генераторе темы (`GenerateThemeVariables.ts` ждёт удалённые в форке скелеты), поэтому
сборка — прямо `rspack build`. Пересобирая клиент, раздавайте копию `dist` (`rspack` удаляет каталог) и
обновляйте её на месте — каталог, смонтированный в край, должен остаться тем же:

```bash
rsync -a --delete-after --exclude '*.map' clients/desktop/dist/ "$KITSULAN_CLIENT_DIR"/
```

Новые файлы сборки ложатся раньше нового `index.html`, старые уходят в конце: открытые страницы не
ломаются, а устаревшие перезагружаются сами.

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

## Время (Р295, Р296)

От часов хоста зависят время в id и сообщениях, токены голоса (живут 5 минут), паспорта файлов
Kitsunebi и сертификаты. Часы ставит система хоста, а не ядро: ядро их только сверяет.

- **Что делает ядро.** Через 10 с после старта и затем раз в час спрашивает время у трёх поставщиков
  (`ru.pool.ntp.org`, `time.cloudflare.com`, `ntp.ix.ru`) и берёт медиану. Итог — поле `clock` в
  `/readyz` (`ok`, `skewed` — расходится больше чем на секунду, `unknown` — никто не ответил, `off`) и
  в `kitsulan-admin status` с ответом каждого источника; при расхождении — предупреждение в журнале.
  Источники — `KITSULAN_TIME_SOURCES` через запятую (`host` или `host:port`), `off` — не сверять.
  Готовности расхождение не мешает.
- **Id не повторяются и при сбитых часах** (Р295): ядро пишет в каталог данных отметку «выдано до» и
  после перезапуска продолжает после неё. Но время новых сообщений тогда опережает настоящее, пока
  часы не догонят, — об этом тоже предупреждение в журнале.

**chrony с несколькими источниками.** chrony сравнивает источники и отбрасывает тот, что врёт:

```bash
sudo apt install chrony         # заменит systemd-timesyncd
```

`/etc/chrony/chrony.conf`:

```
pool ru.pool.ntp.org iburst
server time.cloudflare.com iburst nts
server ntp.ix.ru iburst
makestep 1 3                    # в первые три сверки — сразу на место, а не плавно
rtcsync
```

```bash
sudo systemctl restart chrony
chronyc sources                 # источники и какой выбран
timedatectl                     # System clock synchronized: yes
```

**Своя сеть без интернета.** Время раздаёт одна машина — та, у которой часы с батарейкой и хоть
иногда есть интернет (сервер, NAS, роутер); остальные берут его у неё. На раздающей в
`chrony.conf` добавьте:

```
local stratum 10                # раздавать время, даже когда интернета нет
allow 192.168.1.0/24            # своя сеть
```

На остальных машинах вместо внешних источников — `server 192.168.1.10 iburst`, и ядру —
`KITSULAN_TIME_SOURCES=192.168.1.10`.

**Плата без часов с батарейкой** (Raspberry Pi 4, Orange Pi). До первой синхронизации время у неё —
последнее сохранённое или 1970 год. Пусть Docker стартует только после синхронизации:

```bash
sudo systemctl enable chrony-wait.service
sudo mkdir -p /etc/systemd/system/docker.service.d
printf '[Unit]\nWants=time-sync.target\nAfter=time-sync.target\n' | \
  sudo tee /etc/systemd/system/docker.service.d/time-sync.conf
sudo systemctl daemon-reload
```

**Windows и Linux на одном компьютере.** Windows по умолчанию хранит в аппаратных часах местное время,
Linux — UTC, и после каждой загрузки часы сдвигаются на часовой пояс. Держите их в UTC: в Linux —
`timedatectl set-local-rtc 0`, в Windows — параметр реестра `RealTimeIsUniversal` (DWORD 1) в
`HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation`.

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
