# Паспорт Kitsunebi для KitsuLAN

> Контракт Ш0. Реализация — Ш6. С 28.11 хранилище файлов — Kitsunebi: оно пишется заново вместо
> прототипа Ambershard (Р197, разбор `docs/REVIEW_ambershard.md`). § 1 и § 3 описывают Ambershard, от
> которого Kitsunebi берёт паспорт; § 2, § 4 и § 5 — требования к Kitsunebi.

Паспорт — короткоживущее разрешение на действие с блобами одного неймспейса. Выдаёт его ядро KitsuLAN,
проверяет Ambershard. Клиент грузит и скачивает блобы напрямую в Ambershard, ядро байты не проксирует.

## 1. Что есть в Ambershard сейчас

По `pkg/core/passport.go` и `internal/server/auth.go`:

- JWT, алгоритм `EdDSA` (Ed25519).
- Поля: `action` (`cas:upload`, `cas:download`, `cas:delete`), `resource` (`blake3:<hex>`), `namespace`,
  `iss`, `iat`, `exp`.
- Где передаётся: заголовок `Ambershard-Passport` или `Authorization: Bearer <JWT>`.
- Проверка — только ключом самого узла (`internal/server/gateway.go:167`, 180, 195).
- Скачивание из неймспейса — `GET /v1/{ns_hash}/blob/{hash}`; `ns_hash` — хеш имени неймспейса
  (`pkg/core/namespace.go`).

## 2. Паспорт KitsuLAN

| Поле | Значение |
|---|---|
| `iss` | `kitsulan:<hex открытого ключа инстанса, 64 символа>` |
| `sub` | id пользователя, десятичной строкой — для журнала Ambershard |
| `namespace` | `kitsulan:guild:<guild_id>` — вложения гильдии; `kitsulan:direct:<channel_id>` — вложения личного канала (Р25); `kitsulan:instance` — аватары и значки гильдий (П5) |
| `action` | `cas:upload`, `cas:download` или `cas:delete` |
| `resource` | `cas:download` — `*` (весь неймспейс) или `blake3:<hex>`; `cas:delete` — `blake3:<hex>`; `cas:upload` — пусто: хеш станет известен после загрузки |
| `max_bytes` | только для `cas:upload`: предел размера загрузки |
| `iat`, `exp` | загрузка — 5 минут, скачивание — 1 час, удаление — 1 минута |

**Кто что получает:**

- **Загрузка** — клиент просит у ядра паспорт на конкретную загрузку (команда появится в Ш6). Ядро проверяет
  `PERMISSION_ATTACH_FILES` и предел размера инстанса.
- **Скачивание** — один паспорт на весь неймспейс гильдии на час: без паспорта на каждую картинку. Клиент
  продлевает его у ядра заранее.
- **Удаление** — паспорт выдаёт себе само ядро, когда удаляется сообщение или блоб снимает модерация.
- **Неймспейс инстанса.** Скачивать из него может любой пользователь инстанса: значок гильдии виден по
  инвайту ещё до вступления, аватар — в любой общей гильдии. Загружать — только по паспорту, который
  ядро выдаёт на конкретную загрузку аватара или значка.

Паспорт нельзя отозвать до `exp`, поэтому сроки короткие. Выход из гильдии отрезает доступ не позже чем
через час.

## 3. Что нужно поменять в Ambershard — подтверждено 26.11 (Р26)

1. **Хеш неймспейса и сверка доступа.** Сейчас хеш — 32-битный FNV-1a, и сверка доступа идёт по хешу
   (`RequireNamespaceAuth`, `internal/server/auth.go:67`). При тысячах гильдий хеши двух неймспейсов
   рано или поздно совпадут, и паспорт одной гильдии откроет блобы другой.
   - Хеш — **rapidhash v3**, 64 бита (Р17). Он остаётся ключом хранения и частью URL.
   - Сверка доступа — **по имени** неймспейса: имя приходит в URL, Ambershard сравнивает его с
     подписанным `namespace` паспорта целиком, а хеш считает уже от проверенного имени. Тогда граница
     доступа не зависит от стойкости хеша к подбору: rapidhash не криптографический.
2. **Доверенные подписанты.** Список «`iss` → открытый ключ Ed25519» в конфигурации; `RequirePassport` и
   `RequireNamespaceAuth` выбирают ключ по `iss`.
3. **Проверка `action` и `resource` при скачивании.** Сейчас `RequireNamespaceAuth` пускает с любым
   действительным паспортом неймспейса, даже с паспортом на загрузку.
4. **Паспорт в параметре запроса для `GET` блоба** (`?passport=<JWT>`). `<img src>` и `<video src>` не умеют
   слать заголовки. Так же устроены подписанные ссылки CDN у Discord. В Tauri можно вместо этого добавлять
   заголовок в обработчике своего протокола, но браузерному клиенту нужен параметр.
5. **`max_bytes`** — Ambershard обрывает загрузку, как только поток превысил предел.
6. **Лицензия → AGPL-3.0** (Р4) — сделано 26.11: `LICENSE` и README в ambershard-cdn, пока не закоммичено.
7. **Отдельная ошибка «паспорт истёк»**, отличная от «нет доступа»: `401` и заголовок
   `Ambershard-Error: passport_expired`. Клиент продлевает паспорт у ядра и прозрачно повторяет запрос
   один раз (как `FILE_REFERENCE_EXPIRED` у Telegram).
8. **`exp` проверяется только в начале запроса.** Иначе большая загрузка не уложится в 5 минут
   паспорта.

## 4. Потоки

```
Загрузка:    клиент ──паспорт?──▶ ядро ──JWT──▶ клиент ──PUT байты + JWT──▶ Ambershard ──blake3──▶ клиент
             клиент ──SendMessage(attachments: blake3)──▶ ядро ──HEAD──▶ Ambershard (есть ли блоб, размер)
                                                          ядро ──Oban──▶ воркер превью

Скачивание:  клиент ──GET /v1/{ns_hash}/blob/{hash}?passport=JWT──▶ Ambershard

Удаление:    ядро (удаление сообщения) ──DELETE + JWT ядра──▶ Ambershard (снять закрепление → GC)
```

## 5. На Ш6 (группа Г ревью Ш0)

- **Клиент сверяет BLAKE3** скачанного блоба с его адресом. Узлы Ambershard для клиента недоверенные,
  как CDN-узлы у Telegram.
- **Проверяемые куски для Range и видео.** Для диапазона целого хеша мало: нужен Bao outboard
  (`pkg/cas/bao` в Ambershard) или список хешей кусков.
- **Загрузка по частям с возобновлением**: оборвалась — дослать недостающие части, а не начинать заново.
- **Продление паспорта заранее**, на 80 % срока. Срок считать от `exp - iat` в момент получения, а не
  по локальным часам.
- **`?passport=` и кеш браузера.** Паспорт в URL меняется каждый час, и кеш браузера перестаёт
  попадать. Выбрать одно из трёх: стабильный токен скачивания на сутки, cookie для веб-клиента, свой
  протокол Tauri, который подставляет заголовок. Плюс `Referrer-Policy: no-referrer`, чтобы паспорт
  не утекал в заголовке `Referer`.

## 6. Kitsunebi v0 — как сделано (Ш6а, 28.11)

Репозиторий `kitsunebi` (Elixir/OTP и Rust через NIF, Р207). Отличия от § 1–4 — в пользу Kitsunebi:

| Что | Как |
|---|---|
| Загрузка | `PUT /v1/ns/{неймспейс}/blob`, тело — байты файла; паспорт `cas:upload` с `max_bytes`; ответ `201` `{blake3, size, mime}` |
| Скачивание | `GET` и `HEAD /v1/ns/{неймспейс}/blob/{blake3 hex}`; паспорт `cas:download` с `resource` `*` или `blake3:<hex>`; один диапазон `Range`, `Content-Length`, `ETag` |
| Ссылки ядра (Р205) | `POST …/blob/{hex}/ref` и `…/unref`; паспорта `cas:ref` и `cas:unref` с `resource` `blake3:<hex>`; ответ `{size, mime, refs, meta}`. Вместо `cas:delete`: файл без ссылок старше суток убирает сборщик |
| Неймспейс | имя целиком в адресе (`kitsulan:guild:<id>`, `kitsulan:direct:<id>`, `kitsulan:instance`), сверяется с `namespace` паспорта по имени; rapidhash v3 — только ключ хранения |
| Паспорт | `?passport=`, заголовок `Kitsunebi-Passport` или `Authorization: Bearer`; `iss` — `kitsulan:<hex ключа>`, узел доверяет списку `KITSUNEBI_TRUSTED_ISSUERS`; `exp` и `iat` обязательны, допуск часов 30 с |
| Ошибки | `401` + `Kitsunebi-Error: passport_expired` (продлить и повторить), `passport_invalid`; `403` `passport_forbidden`; `413` `too_large` |
| Отдача | `nosniff`, `CSP: default-src 'none'; sandbox`, `Referrer-Policy: no-referrer`; на месте — только картинки, видео, звук и текст, остальное — `attachment`; `Cache-Control: private` |
| Тип | по первым байтам при загрузке; HTML и SVG — `application/octet-stream` |
| CORS | только источники из `KITSUNEBI_CORS_ORIGINS` |

### 6.1. Ядро KitsuLAN (Ш6а, часть 2)

- `MessageService.RequestAttachmentUpload{channel_id, size_bytes}` → `{upload_url, passport, max_bytes,
  expires_at_ms}`: право `view_channel`, `send_messages`, `attach_files` (в личном канале — участие),
  предел `InstanceLimits.max_attachment_bytes` (50 МБ); `max_bytes` паспорта — заявленный размер.
- `MessageService.GetAttachmentTicket{channel_id}` → `{blob_url, passport, expires_at_ms}`: право читать
  канал; окно — начало часа, срок — сутки; внутри часа билет один и тот же.
- `SendMessage.attachments` — `{blake3, file_name}`: ядро ставит ссылку (`cas:ref`, `sub` — `core`) и
  берёт размер, тип и сведения о картинке из ответа Kitsunebi.
- Удаление сообщения — снятие ссылок (`cas:unref`) через очередь с повторами.
- Ядро пишет свой `iss` в `KITSULAN_ISSUER_FILE`; Kitsunebi читает подписантов из
  `KITSUNEBI_TRUSTED_ISSUERS_FILE`. Внешний адрес узла — `KITSULAN_FILES_URL` (в `GetInstanceInfo`),
  адрес для ядра — `KITSULAN_FILES_INTERNAL_URL`.
