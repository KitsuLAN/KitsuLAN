# HTTP API и Gateway ботов KitsuLAN

Р414 реализует текстовые сообщения и чтение списка каналов. Один набор
обработчиков доступен по двум префиксам, `/api/v1` и `/api/v10`.
Проверены вызовы через `@discordjs/rest` 2.6.3 с переопределённым адресом.
Р415 добавляет [Gateway](#gateway). Совместную работу двух библиотек проверили
на fresh. Команды, голос и интерактивные компоненты не поддерживаются.

## Границы совместимости Б4

Сравнение с [исходниками Fluxer от 16 декабря](https://github.com/fluxerapp/fluxer/tree/f10acbd29c3c987278cf8de975635f8102a11add).
Пути указаны относительно `/api/v10` или `/api/v1`. Для бота действуют
его установка в конкретном сообществе, отсутствие бана и права канала
для `@everyone` и управляемой роли. OAuth2 не заменяет установку.

| Сценарий в срезе Fluxer | KitsuLAN | Необходимый доступ и поведение |
|---|---|---|
| [Gateway](https://github.com/fluxerapp/fluxer/blob/f10acbd29/fluxer_api/src/api/gateway/GatewayController.ts), информация о приложении | GET `/gateway`, `/gateway/bot`, `/oauth2/applications/@me`, `/users/@me` | Токен бота. Один шард. Карточка приложения не раскрывает владельца |
| Список каналов и карточка канала | GET `/guilds/{id}/channels`, `/channels/{id}`, события READY и GUILD_CREATE | Видимые текстовые и новостные каналы, форумы и медиаканалы. При удалении установки приходит GUILD_DELETE |
| [История сообщений](https://github.com/fluxerapp/fluxer/blob/f10acbd29/fluxer_api/src/api/channel/controllers/MessageController.ts) | GET `/channels/{id}/messages` и отдельного сообщения | Итоговое право «Читать историю» в канале |
| Отправка, изменение, удаление | POST в коллекцию, PATCH и DELETE своего сообщения | Право отправки в канале или ответов в ветках. Чужое сообщение при изменении даёт 404 |
| MESSAGE_CREATE, MESSAGE_UPDATE, MESSAGE_DELETE | Только текущая сессия. Правка и удаление относятся к ранее переданным сообщениям | «Получать новые сообщения», GUILD_MESSAGES и для текста MESSAGE_CONTENT. История не требуется |
| [Возобновление с пропущенными событиями](https://github.com/fluxerapp/fluxer/blob/f10acbd29/fluxer_gateway/test/fluxer_gateway/gateway/scenario_resume_test.gleam) | RESUME возвращает INVALID_SESSION с `false` | Заново выполнить IDENTIFY. Пропущенные сообщения можно запросить с `after` при доступе к истории. Это не восстанавливает пропущенные события удаления |
| [Ветки](https://github.com/fluxerapp/fluxer/blob/f10acbd29/fluxer_api/src/api/channel/controllers/ThreadController.ts) | Публичные ветки, включая посты форумов и медиаканалов | Требуется управляемая роль. Закрытые для записи и архивные ветки доступны для чтения с правом на историю |
| Загрузка и [новый файл при правке](https://github.com/fluxerapp/fluxer/blob/f10acbd29/fluxer_api/src/api/channel/services/message/MessageEditService.ts) | POST `/channels/{id}/attachments` даёт 404. Multipart и непустые вложения в сообщении дают 400 | PATCH с `upload_filename` отклоняется целиком, текст и время правки сохраняются |
| [ЛС при общем сообществе](https://github.com/fluxerapp/fluxer/blob/f10acbd29/fluxer_api/src/api/user/tests/UserChannelService.test.ts) | POST `/users/@me/channels`, чтение и запись в ЛС закрыты, 404 | В 3.1.6 действует общий запрет даже при разрешённых обычных ЛС. Отдельных настроек для ботов по сообществам пока нет |
| [OAuth2](https://github.com/fluxerapp/fluxer/blob/f10acbd29/fluxer_api/src/api/oauth/OAuth2Controller.ts) | Код с PKCE S256, обновление и отзыв. GET `/users/@me` и `/users/@me/guilds` с Bearer | Только `identify` и `guilds` по отдельному согласию. Серверный клиент также предъявляет секрет |

### Проверка на fresh 26.12.2026

Ядро `94d3a712`, три узла. Временный прокси на loopback направлял Gateway
discord.js 14.28.1 и discord.py 2.7.1 на разные узлы. Контрольные REST-запросы
отправлялись через противоположный узел. Установками управляли через третий.
Оба клиента одновременно отправляли и получали сообщения. Проверены правка,
удаление, независимое отключение истории, отправки и событий. После удаления
установки запросы к сообществу дали 403. Повторная установка возобновила
доставку без выдачи пропущенного. После разрыва discord.py вошёл заново.
Сообщение за время разрыва стало доступно через REST после выдачи истории.
Отзыв токенов через IdentityService закрыл оба сокета с кодом 4004.
Повторная идентификация дала 4004, REST вернул 401.

Для двух тестовых аккаунтов согласие оформлялось через обработчики
IdentityService. Обмен, обновление, чтение профиля и сообществ проверены
по HTTP через разные узлы. Без согласия на список сообществ получен 403,
без секрета серверного клиента 401, с неверным PKCE 400. Проверены отзыв
пользователем, отзыв через HTTP и повторное использование старого refresh.
Отзыв OAuth не остановил ботов. Приложения удалены, fresh возвращён на Alpha 3.

## Как подключить

1. В настройках пользователя откройте «Приложения». Создайте приложение
   и бота, запросите нужные права. Сохраните токен при выпуске.
2. Передайте управляющему сообществом только ID приложения.
   В настройках сообщества он открывает «Боты», проверяет запрос
   и подтверждает установку. Для примера ниже нужны отправка и история.
3. Укажите адрес своего инстанса в `KITSULAN_ORIGIN`, ID канала в
   `KITSULAN_CHANNEL` и секрет в `KITSULAN_BOT_TOKEN`. Передавайте секрет
   серверному процессу. Не включайте его в код, URL и журналы.
4. Установите `@discordjs/rest@2.6.3` в проекте бота. Пример для Node.js
   в файле с расширением `.mjs` выполняет одну отправку в указанный канал.

```js
import {REST} from '@discordjs/rest';

const origin = new URL(process.env.KITSULAN_ORIGIN);
if (origin.protocol !== 'https:') throw new Error('HTTPS required');
const api = new REST({api: origin.origin + '/api', version: '10'})
  .setToken(process.env.KITSULAN_BOT_TOKEN);
const me = await api.get('/users/@me');
const path = '/channels/' + process.env.KITSULAN_CHANNEL + '/messages';
const sent = await api.post(path, {body: {content: 'Сборка завершена'}});
const message = await api.get(path + '/' + sent.id);
console.log(me.id, message.id);
```

Контроль адреса позволяет выбрать свой инстанс через [RESTOptions.api](https://discord.js.org/docs/packages/rest/main/RESTOptions%3AInterface).
При работе напрямую используйте заголовок `Authorization: Bot <токен>`.
ID в JSON — десятичные строки. Для времени используйте `timestamp`
и `edited_timestamp`. У KitsuLAN собственная эпоха Snowflake.

## Маршруты относительно префикса

| Метод | Путь | Результат |
| --- | --- | --- |
| GET | `/users/@me` | Карточка бота |
| GET | `/guilds/{guild_id}/channels` | Видимые каналы без веток |
| GET | `/guilds/{guild_id}/threads/active` | Активные публичные ветки |
| GET | `/channels/{channel_id}/threads/archived/public` | Архив родительского канала, `before` в ISO 8601, `limit` от 1 до 100, признак `has_more` |
| GET | `/channels/{channel_id}` | Карточка канала или ветки |
| GET | `/channels/{channel_id}/messages` | От новых к старым, параметр `limit` от 1 до 100, по умолчанию 50. Один курсор `before` или `after` |
| GET | `/channels/{channel_id}/messages/{message_id}` | Одно сообщение |
| POST | `/channels/{channel_id}/messages` | Отправленное сообщение |
| PATCH | `/channels/{channel_id}/messages/{message_id}` | Изменённое сообщение бота |
| DELETE | `/channels/{channel_id}/messages/{message_id}` | Удаление сообщения бота, HTTP 204 |

Для POST и PATCH передайте JSON вида `{"content":"Текст"}`. Максимум
4000 символов, тело до 32 КиБ. Упоминания в отправленных ботом текстах
не вызывают уведомления, включая `@everyone`. Поддерживаются только текст
и базовые сведения об авторе и сообщении. Вложения, карточки, упоминания
пользователей и ролей не раскрываются в массивах ответа. Личные каналы,
создание веток, создание и настройка каналов, публикация новостей и загрузка файлов
не входят в Р414. При POST можно задать `nonce` и `enforce_nonce: true`, как делают
некоторые SDK. При повторе тем же ботом в том же канале в течение 24 часов
возвращается уже созданное сообщение. Другой текст с тем же номером
отклоняется, удалённое сообщение не создаётся заново. Без этого флага
повторный POST создаёт новое сообщение.

## Доступ и ограничения

Для установки и управления нужны одновременно «Управлять сообществом»
и «Управлять ролями». Действуют иерархия ролей и предел собственных прав.
Разработчик может расширить запрос без смены токена. В сообществе новые
права роли подтверждают в разделе «Боты». Роль нельзя выдать человеку,
отредактировать или удалить как обычную. Удаление установки снимает роль.

- Клиент передаёт `use_role=true` в InstallGuildBot. Старые установки до
  сохранения в новом клиенте работают с прежними ограничениями на текстовые
  и новостные каналы, историю и отправку. Обратного переключения нет.
- Права роли складываются с `@everyone`. Затем применяются переопределения
  для `@everyone` и роли бота в канале или унаследованные от категории.
  Снятый флажок не отменяет унаследованное право. Для запрета или открытия
  закрытого канала настройте переопределение роли бота в этом канале.
- Публичные ветки наследуют доступ родителя. Для ответов проверяется
  «Отправлять сообщения в ветках». Подставляйте ID ветки вместо ID канала
  в маршруты сообщений. В форуме и медиаканале пишите в существующий пост.
  Блокировка и архив запрещают также правку и удаление. Приватные ветки скрыты.
- «Читать историю» проверяется и для отдельного сообщения. Для изменения
  и удаления своих сообщений достаточно права отправки, чужие менять нельзя.
- Коды ответов включают 400 для неверных данных, 401 для недействительного
  токена, 403 для недостаточных прав, 404 для скрытых и отсутствующих
  объектов. При 429 учитывайте `Retry-After` и `retry_after` в секундах.
  Действуют медленный режим канала, ограничение 50 запросов в секунду
  на бота и ограничение по IP.
- Отзыв токена действует для всех установок. Удаление установки закрывает
  доступ к одному сообществу. После изменения прав перезапуск не нужен.

## Воспроизводимая проверка

Из `services/core` при настроенной тестовой базе запустите следующие команды.
Зависимость устанавливается отдельно от пакетов KitsuLAN.

```sh
dir=$(mktemp -d)
npm install --prefix "$dir" --ignore-scripts --no-audit --no-fund @discordjs/rest@2.6.3
KL_DISCORD_REST_MODULES="$dir/node_modules" mix test test/kitsulan_web/bot_api_test.exs
```

Сценарий запускает тестовый HTTP-сервер на loopback и выдаёт токен
временного бота. Он проверяет профиль, список каналов, карточку канала,
активные ветки, ответ в ветку, чтение, изменение, историю, удаление и ответ 404. Без переменной
`KL_DISCORD_REST_MODULES` выполняются обычные проверки ядра.

Для сопоставления маршрутов см. [HTTP API Fluxer](https://docs.fluxer.com/http-api/),
[сообщения Fluxer](https://docs.fluxer.com/http-api/messages/) и
[сообщения Discord](https://docs.discord.com/developers/resources/message).

## Gateway

В настройках приложения запросите **«Получать новые сообщения»**.
Существующий бот может добавить этот запрос без замены токена.
В настройках сообщества откройте **Боты → Разрешения** и подтвердите
выдачу. По умолчанию флажок снят. Выдача и отзыв действуют на подключённого
бота. Право «Читать историю» относится к REST и выдаётся независимо.

### Подключение

- `GET /api/v10/gateway/bot` с токеном бота сообщает адрес WebSocket.
  Поддерживается одно соединение без разделения на несколько шардов.
  Поле `session_start_limit` служит для совместимости с клиентами и
  не является счётчиком оставшейся квоты.
- `GET /api/v10/oauth2/applications/@me` возвращает минимальную карточку
  для запуска SDK. В обязательном для клиента поле `owner` передаётся
  карточка бота. Реальный владелец приложения скрыт. Не используйте эту
  карточку для проверки полномочий.
- `/api/v10/gateway/ws?v=10&encoding=json` принимает JSON-кадры.
  Поддерживается также префикс `/api/v1`. При использовании собственного
  прокси сохраните Host с внешним портом и заголовки WebSocket Upgrade.
  Для локальной проверки доступен ws на loopback. Снаружи нужен wss.
  При `KITSULAN_TLS=off` Angie ожидает TLS на внешнем Ingress. Без
  `X-Forwarded-Proto` он подставляет https и Gateway объявляет wss.
  Для локального HTTP укажите схему http на доверенном тестовом прокси.
- После HELLO (10) отправьте IDENTIFY (2) с полями `token` и `intents`
  в `d`. Здесь нужен сам токен без префикса Bot. Отправляйте HEARTBEAT
  (1) с последним номером события каждые `heartbeat_interval` мс.
  Сервер подтверждает пульс пакетом 11. RESUME (6) возвращает INVALID_SESSION
  (9) с `false`. После разрыва требуется новая идентификация.
- READY и GUILD_CREATE содержат минимальный снимок сообществ и доступных
  каналов. Перечень людей, их статусы и личность
  владельца не передаются. Для сообщений укажите GUILD_MESSAGES (512),
  для текста также MESSAGE_CONTENT (32768). В примерах вместе с GUILDS
  это 33281. Для GUILDS (1) в GUILD_CREATE есть активные ветки в `threads`.
  THREAD_CREATE, THREAD_UPDATE и THREAD_DELETE отражают изменения доступных
  веток. При потере видимости клиент получает THREAD_DELETE, при возврате
  доступа к активной ветке получает THREAD_CREATE. Архивирование видимой
  ветки с правом истории приходит как THREAD_UPDATE. Для доставки сообщений
  в ветке требуется то же отдельное согласие, что и в обычном канале.
- MESSAGE_CREATE приходит для новых сообщений. MESSAGE_UPDATE и
  MESSAGE_DELETE выдаются только для сообщений, уже доставленных в этой
  сессии. Сервер помнит до 2048 идентификаторов на соединение и очищает
  набор при обновлении установок. Нет выдачи пропущенных сообщений.
  Сервер отправляет текстовые кадры JSON без сжатия.

Названия событий и кодов соответствуют [справочнику Discord](https://docs.discord.com/developers/events/gateway-events).
Поддерживается перечисленная часть протокола. В частности, служебные поля
состава сообщества и ролей не описывают фактические права бота. Проверка
доступа выполняется ядром на каждом действии.

### discord.js 14.28.1

```js
import {Client, Events, GatewayIntentBits as I} from 'discord.js';

const origin = new URL(process.env.KITSULAN_ORIGIN);
if (origin.protocol !== 'https:') throw new Error('HTTPS required');
const client = new Client({
  rest: {api: origin.origin + '/api'},
  intents: [I.Guilds, I.GuildMessages, I.MessageContent],
});
client.on(Events.MessageCreate, async message => {
  if (!message.author.bot && message.content === '!ping') {
    await message.channel.send('pong');
  }
});
await client.login(process.env.KITSULAN_BOT_TOKEN);
```

### discord.py 2.7.1

В этой версии мы переопределяем два адреса внутри библиотеки до входа.
Изменение действует на весь процесс. Выделите для KitsuLAN отдельный
процесс и перепроверьте настройку при обновлении библиотеки. В обоих
примерах для ответа боту дополнительно требуется право отправки.

```python
import os
import discord
from discord.gateway import DiscordWebSocket
from discord.http import Route
from yarl import URL

origin = URL(os.environ["KITSULAN_ORIGIN"]).origin()
if origin.scheme != "https":
    raise ValueError("HTTPS required")
Route.BASE = str(origin / "api/v10")
DiscordWebSocket.DEFAULT_GATEWAY = origin.with_scheme("wss") / "api/v10/gateway/ws"
client = discord.Client(intents=discord.Intents(
    guilds=True, guild_messages=True, message_content=True,
))

@client.event
async def on_message(message):
    if not message.author.bot and message.content == "!ping":
        await message.channel.send("pong")

client.run(os.environ["KITSULAN_BOT_TOKEN"])
```

### Проверка библиотек

Из `services/core` при настроенной тестовой базе, Node.js и uv выполните

```sh
dir=$(mktemp -d)
npm install --prefix "$dir" --ignore-scripts --no-audit --no-fund discord.js@14.28.1 @discordjs/rest@2.6.3
uv venv "$dir/.venv"
uv pip install --python "$dir/.venv/bin/python" discord.py==2.7.1
KL_BOT_SDK_DIR="$dir" KL_DISCORD_REST_MODULES="$dir/node_modules" mix test test/kitsulan_web/bot_gateway_test.exs test/kitsulan_web/bot_api_test.exs test/kitsulan_web/oauth_provider_test.exs
```

Оба клиента подключаются к временному серверу KitsuLAN на loopback,
дожидаются готовности, находят канал, отправляют текст через REST и
получают его через WebSocket. Тесты ядра дополнительно проверяют события
от обычного пользователя, ограничения каналов, отзыв и повтор отправки.

## OAuth2

Приложение может читать данные с согласия пользователя. Установка бота,
его токен и права в сообществе независимы от OAuth2. Почта, привязки,
история сообщений и команды клиента приложению недоступны.

1. В настройках «Приложения» создайте приложение и откройте OAuth2.
   ID приложения служит `client_id`. Укажите один точный адрес возврата
   HTTPS с простым путём без параметров и фрагмента. Для локальной
   разработки разрешён HTTP на `localhost`, `127.0.0.1` и `[::1]`.
   Публичный клиент работает без секрета. Для серверного выберите
   соответствующую опцию и сохраните секрет при выпуске. Изменение
   настроек отзывает прежние коды и разрешения и заменяет секрет.
2. Для каждого входа создайте независимые случайные `state` и
   `code_verifier`, сохраните их в сеансе приложения. Для обоих подходит
   base64url от 32 случайных байтов без дополнения. По [RFC 7636](https://www.rfc-editor.org/rfc/rfc7636.html)
   вычислите `code_challenge = BASE64URL(SHA256(ASCII(code_verifier)))`
   без дополнения. Откройте в браузере `/oauth2/authorize` на инстансе
   с URL-кодированными параметрами `client_id`, `response_type=code`,
   `redirect_uri`, `state`, `scope`, `code_challenge` и `code_challenge_method=S256`.
   Запросите `identify`, `guilds` либо оба через пробел. Если запрошены оба,
   пользователь может снять доступ к списку сообществ.
3. Проверьте `state` при возврате, в том числе при `error=access_denied`.
   Одноразовый `code` действует две минуты. Отправьте форму
   `application/x-www-form-urlencoded` методом POST на `/api/v1/oauth2/token`
   с `grant_type=authorization_code`, `code`, прежним `redirect_uri`,
   `code_verifier` и `client_id`. Серверные клиенты передают ID и секрет
   через HTTP Basic либо `client_id` и `client_secret` в теле формы.
   Те же способы аутентификации действуют для обновления и отзыва.
4. Ответ содержит `token_type=Bearer`, `access_token`, `expires_in` в секундах,
   `refresh_token` и фактический `scope`. Передавайте токен доступа только
   в заголовке `Authorization: Bearer <access_token>`. Вместо `/api/v1`
   также доступен префикс `/api/v10`.

| Право | Метод | Данные |
| --- | --- | --- |
| `identify` | `GET /api/v1/users/@me` | ID, имя пользователя и отображаемое имя |
| `guilds` | `GET /api/v1/users/@me/guilds` | ID и названия текущих сообществ |

Доступ действует до часа. Для обновления отправьте на тот же адрес выдачи
форму с `grant_type=refresh_token` и `refresh_token`. Сохраните новую пару
атомарно. Предыдущий токен доступа сразу перестаёт работать. Обновляйте
последовательно, без параллельных запросов. Повторное предъявление
использованного кода с верным PKCE или старого refresh-токена отзывает
всю соответствующую цепочку. Через 30 дней от первого обмена кода
потребуется новое согласие. См. [RFC 9700, раздел 4.14](https://www.rfc-editor.org/rfc/rfc9700.html#section-4.14).

Для завершения сеанса отправьте форму с `token` (текущий access или refresh)
на `POST /api/v1/oauth2/token/revoke`. В «Авторизованных приложениях»
пользователь может отозвать сразу все разрешения приложения. Отключите
журналирование параметров на адресе возврата и не записывайте тела запросов
и ответов с секретами в журналы приложения и прокси.
