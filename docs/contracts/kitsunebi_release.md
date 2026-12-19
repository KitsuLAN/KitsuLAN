# Публичные файлы и релизы Kitsunebi (Р307)

Общие правила v1, контрольные данные и пример работы без KitsuLAN находятся
в [репозитории Kitsunebi](https://github.com/KitsuLAN/kitsunebi/tree/main/docs/contracts).
Здесь сохранены правила интеграции с KitsuLAN и история решений.

> Контракт разбора «В» — `docs/REVIEW_public_content.md`. Реализация: узел Kitsunebi (публичные
> неймспейсы, указатели), `kitsunebi-core::release` (формат, проверка на Rust — клиент и лаунчеры),
> ядро KitsuLAN (`Kitsulan.Releases`, подпись указателя), клиент (канал «Релизы», страница релиза).

Публичное — читается без паспорта и без ядра. Узел отдаёт файл по адресу содержимого, указатель
называет последнюю версию релиза, подпись указателя проверяется ключом из его издателя. Кто угодно может
раздавать те же байты по тем же путям: проверка не зависит от источника.

## 1. Публичный неймспейс

- Подписант делает неймспейс публичным или снова закрытым: `PUT /v1/ns/{ns}/public`, тело
  `{"public": true|false}`, паспорт с действием `ns:public` и без ресурса. Ключ неймспейса — как у
  всех (Р300): от подписанта и имени.
- У KitsuLAN публичный неймспейс сообщества — `kitsulan:public:{guild_id}`; публикуют в него только
  версии релизов.
- Чтение без паспорта — по адресу, без неймспейса в пути:

  | Путь | Что |
  |---|---|
  | `GET`/`HEAD /v1/public/{blake3}` | файл, `Range` — как у вложений |
  | `GET /v1/public/{blake3}/outboard` | дерево BLAKE3 |
  | `GET /v1/public/{blake3}/verified` | проверяемый диапазон (`Range`) |
  | `GET /v1/public/{blake3}/size-proof` | доказательство размера |

- Файл отдаётся, если лежит хоть в одном публичном неймспейсе узла и на него стоит ссылка подписанта:
  только загруженный (ещё не опубликован) и снятый (ссылку убрали) не отдаются, хоть сборщик их ещё не
  убрал. Нет файла, файл в закрытых неймспейсах, файл без ссылки — одинаковый пустой `404`.
- Ответ — `Cache-Control: public, max-age=31536000, immutable`; CORS — `*`, методы `GET`, `HEAD`,
  `OPTIONS`, заголовок `Range`.

## 2. Манифест версии

Обычный файл публичного неймспейса, JSON:

```json
{
  "format": "kitsunebi-release/1",
  "name": "Сборка модов",
  "version": "1.1",
  "notes": "Хотфикс настроек",
  "files": [{"path": "config/b.toml", "blake3": "<64 hex>", "size": 11}],
  "includes": []
}
```

- `name` — от 1 до 64 символов, без `/`, управляющих символов и пробелов по краям; одно у всех версий
  релиза. `version` — от 1 до 64 символов. `notes` — до 16 КиБ.
- `path` — части через `/`, без пустых, `.`, `..`, без `\`, `:` и управляющих символов, до 1024 байтов;
  пути не повторяются. Одно содержимое под двумя путями — можно.
- `includes` — адреса других манифестов (сборка из релизов).
- Лишние поля — отказ. Формат по пределам: до 200 000 файлов, до 256 включений; ядро KitsuLAN
  публикует до 1000 файлов за версию.
- Адрес манифеста — BLAKE3 его байтов: получатель сверяет его с указателем.

## 3. Указатель

JWS compact, подпись Ed25519 ключом издателя:

- заголовок — `{"alg":"EdDSA","typ":"kitsunebi-release"}`: по `typ` указатель не выдать за паспорт
  (`typ: JWT`) и наоборот;
- поля — `iss` (`kitsulan:<hex открытого ключа>`), `namespace`, `name`, `seq` (от 1, растёт с каждой
  версией и со снятием), `manifest` (адрес, hex; у снятого — `null`), `withdrawn` (`true` тогда и
  только тогда, когда `manifest` — `null`), `iat`; лишние поля — отказ.

Узел принимает указатель от кого угодно — он сам себя подтверждает: `PUT /v1/public/releases`, тело —
указатель. Условия: подпись доверенного подписанта, неймспейс публичный, номер больше прежнего, манифест
лежит в неймспейсе. Ответы: `200 {"seq"}`; тот же указатель ещё раз — `200`; `400 pointer_invalid`,
`409 not_public`, `409 manifest_missing`, `409 stale`.

Чтение — как прислали, подпись проверяет получатель:

- `GET /v1/public/releases/{неймспейс}/{название}` — `{"pointers": [...]}`, по одному у подписанта; нет
  — пустой `404`;
- `GET /v1/public/releases/{неймспейс}` — все релизы неймспейса, снятые тоже; закрытый неймспейс —
  пустой список.

Ответ — `Cache-Control: public, max-age=30`. Из нескольких верных указателей одного издателя берут
больший `seq`.

## 4. Источники и зеркала (В3)

Список источников неймспейса — подписанный издателем документ, JWS `{"alg":"EdDSA","typ":"kitsunebi-sources"}`:
поля `iss`, `namespace`, `sources` (до 16 адресов API узлов: `http://` или `https://` и хост, без запроса,
фрагмента и `/` в конце; к адресу добавляют `/v1/public/…`), `seq` (растёт), `iat`; лишние поля — отказ.
У KitsuLAN первый источник — узел инстанса (`files_url`), за ним зеркала сообщества
(`release.v1.SetReleaseSources`).

- `PUT /v1/public/sources` — документ как тело; условия и ответы — как у указателя (`400 sources_invalid`,
  `409 not_public`, `409 stale`).
- `GET /v1/public/sources/{неймспейс}` — `{"sources": [...]}`, по одному у подписанта.
- `GET /v1/public/namespaces[?issuer=…]` — `{"namespaces": [{"issuer", "name"}]}`: что брать зеркалу.

**Зеркало** — узел Kitsunebi с `KITSUNEBI_FOLLOW=издатель@источник,…`. Раз в
`KITSUNEBI_MIRROR_INTERVAL` секунд (300) оно берёт у источников публичные неймспейсы издателя, списки
источников, указатели, манифесты и файлы последних версий — целиком, файл принимается, только если его
байты сходятся с адресом, — и отдаёт их теми же путями. Прежние версии отпускает, снятые релизы убирает.
Документы издателя, за которым следит, зеркало принимает, паспорта — нет; ходит оно только к источникам из
своей настройки, не по адресам из подписанного списка.

**Клиенты.** Карточка релиза берёт манифест у первого ответившего источника и сверяет его с адресом;
большой файл загрузчик качает со всех источников сразу, отказ одного источника — не отказ загрузки.
Страница релиза запоминает подписанный список источников и, если узел инстанса не ответил, берёт релиз с
зеркал (подпись издателя проверяется заново).

## 5. Ссылки

- Страница релиза инстанса — `{адрес инстанса}/r/{guild_id}/{название}`: отдельный документ сборки
  клиента, читается без входа и без ядра; узел — за `{адрес инстанса}/files/`.
- Ссылка для лаунчеров и зеркал — `kitsulan-release:{издатель}/{неймспейс}/{название}`: издатель
  в ссылке — ключ, которым проверяется указатель из любого источника.

## 6. Общие векторы

Ключ Ed25519 из 32 байтов `0x07`; издатель
`kitsulan:ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c`. Поля — в порядке возрастания
ключа (так их пишет Jason):

```json
{"iat":1796083200,"iss":"kitsulan:ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c","manifest":"5a8be2ec56f9f24c7c1a4cd55a5a8e3a8a1c3a2be1e53e1bd3a0b6dbe7e58c22","name":"Сборка WoW","namespace":"kitsulan:public:1","seq":3,"withdrawn":false}
```

Указатель (подпись детерминирована — у всех реализаций та же строка):

```
eyJhbGciOiJFZERTQSIsInR5cCI6ImtpdHN1bmViaS1yZWxlYXNlIn0.eyJpYXQiOjE3OTYwODMyMDAsImlzcyI6ImtpdHN1bGFuOmVhNGE2YzYzZTI5YzUyMGFiZWY1NTA3YjEzMmVjNWY5OTU0Nzc2YWViZWJlN2I5MjQyMWVlYTY5MTQ0NmQyMmMiLCJtYW5pZmVzdCI6IjVhOGJlMmVjNTZmOWYyNGM3YzFhNGNkNTVhNWE4ZTNhOGExYzNhMmJlMWU1M2UxYmQzYTBiNmRiZTdlNThjMjIiLCJuYW1lIjoi0KHQsdC-0YDQutCwIFdvVyIsIm5hbWVzcGFjZSI6ImtpdHN1bGFuOnB1YmxpYzoxIiwic2VxIjozLCJ3aXRoZHJhd24iOmZhbHNlfQ.eo8wXDXQj__LRJq3JlILHAOLwbDOl10T2x7sh5CRt9OYjtKbi03-G-w-uQg7Qwdi5GjA25n3zSrEVcpTwFxHAg
```

Список источников — тот же ключ, поля:

```json
{"iat":1796083200,"iss":"kitsulan:ea4a6c63e29c520abef5507b132ec5f9954776aebebe7b92421eea691446d22c","namespace":"kitsulan:public:1","seq":2,"sources":["https://chat.example/files","https://mirror.example"]}
```

```
eyJhbGciOiJFZERTQSIsInR5cCI6ImtpdHN1bmViaS1zb3VyY2VzIn0.eyJpYXQiOjE3OTYwODMyMDAsImlzcyI6ImtpdHN1bGFuOmVhNGE2YzYzZTI5YzUyMGFiZWY1NTA3YjEzMmVjNWY5OTU0Nzc2YWViZWJlN2I5MjQyMWVlYTY5MTQ0NmQyMmMiLCJuYW1lc3BhY2UiOiJraXRzdWxhbjpwdWJsaWM6MSIsInNlcSI6Miwic291cmNlcyI6WyJodHRwczovL2NoYXQuZXhhbXBsZS9maWxlcyIsImh0dHBzOi8vbWlycm9yLmV4YW1wbGUiXX0.OB37PKng5KgQPv4fOHG1HGV8M5DcJiOXBQpTYU3auQXzbZJDMGPfpxgCf5EO_IkElRc61a3QSu-kQPv1x5XKBw
```

Векторы проверяют `kitsunebi-core` (`release::tests`) и узел (`Kitsunebi.ReleaseTest`): подпись на Rust и
на Elixir даёт эти строки, разбор — эти поля.
