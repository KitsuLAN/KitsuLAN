# А7. Оповещения KitsuLAN

Установите локальный агент на Linux VM с KitsuLAN. Он читает `/readyz` через
loopback, включая результаты проверки записи в PostgreSQL. Второй агент на
другой площадке проверяет сайт и TLS для TURN. В комплекте есть Prometheus и
Alertmanager для каждого узла. Если они уже есть, достаточно одного сервиса
`agent` на узел. Профиль `monitoring` основного Compose для метрик ядра
на порту 9568 работает независимо.

## Локальный запуск

Из корня репозитория подготовьте настройки **вне checkout**. Для обычного
Docker на Linux агент читает файл от UID/GID 10001. Выделите этот GID только
ему. При remap UID/GID скорректируйте владельца на хосте. Не включайте файл
в отчёты диагностики. Создавайте пустой файл только при первой настройке.

```sh
sudo mkdir -p /etc/kitsulan
sudo sh -c 'set -C; umask 077; : > /etc/kitsulan/watch.json'
sudoedit /etc/kitsulan/watch.json
sudo chown root:10001 /etc/kitsulan/watch.json
sudo chmod 0440 /etc/kitsulan/watch.json
```

Минимальная конфигурация без отправки в Telegram

```json
{"mode":"local","alias":"alpha","core_port":4000,"require_backup":true}
```

Укажите опубликованный на loopback порт ядра (`KITSULAN_PORT`). Для А4
включите `require_backup`, чтобы отсутствие локальных меток Restic считалось
ошибкой. По умолчанию выключено. Агент не проверяет хранилище PBS и успешность
внешней репликации. Псевдоним начинается с латинской буквы, до 32 символов,
затем допустимы также цифры, дефис и подчёркивание. Выберите нейтральное имя.

```sh
cd deploy/monitoring/alerts
docker compose up -d --build
docker compose ps
curl -fsS http://127.0.0.1:19095/metrics
curl -fsS http://127.0.0.1:19090/api/v1/targets
curl -fsS http://127.0.0.1:19093/api/v2/alerts
```

Все три процесса используют сеть хоста и слушают только loopback. Нужна
доверенная VM. Не публикуйте порты через Angie. После замены секрета выполните
`docker compose up -d --force-recreate agent`. Для другого пути задайте
`KITSULAN_WATCH_FILE`. История и состояние групп хранятся в отдельных томах
проекта `kitsulan-watch`, независимо от обновлений А3.

## Telegram и Xray

Для включения добавьте объект `telegram` в тот же JSON. Замените учебные
значения локально. Пример с HTTP CONNECT

```json
{
  "mode": "local", "alias": "alpha", "require_backup": true,
  "telegram": {
    "token": "123:REPLACE_ME", "chat_id": "-42", "via": "http",
    "proxy": {"port": 10809, "user": "monitor", "password": "REPLACE_ME"}
  }
}
```

Для SOCKS5 используйте `"via":"socks5"` и соответствующий порт. Имя и пароль
длиной 1–128 символов из `A-Za-z0-9_=-`. Используйте отдельный случайный
пароль. Пример одного входа в массиве `inbounds` работающего Xray

```json
{
  "tag": "kitsulan-alerts", "listen": "127.0.0.1", "port": 10809,
  "protocol": "http",
  "settings": {"accounts": [{"user":"monitor","pass":"REPLACE_ME"}]}
}
```

Для SOCKS5 задайте `"protocol":"socks"` и `"auth":"password"` в `settings`.
Ограничьте доступ отдельными учётными данными отправителя. В Xray направьте
этот вход только в нужный туннель, без прямого запасного выхода, отключите
журнал доступа. Настройки Xray также содержат пароль. Проверьте права на файл.
Агент использует только прокси на 127.0.0.1, имя назначения передаёт прокси,
при отказе возвращает 503 в Alertmanager. Проверка порта подтверждает лишь
TCP-соединение. Ошибки авторизации и внешнего маршрута видны при отправке.

Прямой маршрут нужно указать явно, без объекта `proxy`

```json
{"token":"123:REPLACE_ME","chat_id":"-42","via":"direct"}
```

Агент формирует текст по фиксированному справочнику. Передаются псевдоним,
важность, состояние, тип проблемы и время UTC. Telegram также получает
необходимые для доставки токен, ID чата и адрес выхода. Метки, аннотации,
ответы API и журналы в сообщение не включаются. Не передавайте токен
в аргументах команд. Без блока Telegram события видны в интерфейсе
Alertmanager, webhook отвечает 204 без отправки.

## Проверка снаружи

На независимом хосте с другим интернет-каналом запустите тот же Compose с
отдельным файлом, другим ботом и маршрутом, независимым от домашнего Xray.

```json
{
  "mode":"external", "alias":"alpha-out",
  "site":"chat.example.org", "turn":"turn.example.org",
  "telegram":{"token":"456:REPLACE_ME","chat_id":"-42","via":"direct"}
}
```

Укажите DNS-имена без схем и портов. Сайт должен вернуть HTTP 200 и
`{"status":"ok"}` на HTTPS `/health`. Для необязательного `turn` проверяется
TLS с SNI на 443. Для проверки реальной передачи медиа нужен тест А5.
Внешний агент не запрашивает `/readyz`. При остановке локального агента
его собственный webhook также недоступен. Для отказов мониторинга и Xray
настройте дополнительный независимый получатель в существующем Alertmanager.

## Существующий мониторинг

Запустите `docker compose up -d --build agent`. Добавьте в Prometheus задание
из [prometheus.yml](prometheus.yml) с именем `kitsulan-watch` и подключите
[rules.yml](rules.yml) через `rule_files`. Для удалённого сервера используйте
постоянный SSH-туннель, например на узле Prometheus и Alertmanager

```sh
ssh -NT -o ExitOnForwardFailure=yes -L 127.0.0.1:19095:127.0.0.1:19095 alpha
```

Порт должен быть доступен из сетевого пространства обоих процессов.
Скопируйте получателя из [alertmanager.yml](alertmanager.yml) и добавьте
дочерний маршрут в `route.routes` существующего Alertmanager. Сохраните
другие маршруты и при необходимости добавьте `continue: true`.

```yaml
- receiver: kitsulan
  matchers: ['job="kitsulan-watch"', 'alertname=~"Kitsu.*"']
  group_by: [alertname, instance]
  group_wait: 15s
  group_interval: 1m
  repeat_interval: 4h
```

Для нескольких узлов используйте отдельные порты туннелей и получателей,
добавьте условие по `instance` для каждого. Псевдоним принадлежит отправителю.
Потеря туннеля блокирует и этот webhook. Следите за `up` через независимый
маршрут. Не направляйте на webhook посторонние правила.

## Проверки

Опрос каждые 30 с. Недоступность БД учитывается через минуту, ядра, голоса,
файлов и сайта через две. Диск и хранилище используют пороги ядра. Срок TLS
менее семи дней, три наблюдаемых перезапуска за десять минут и просрочка
копии на два интервала вызывают отдельные оповещения. Между опросами могут
пройти незамеченные перезапуски. Повтор при длительной проблеме через четыре
часа. При HTTP 503 повторяет Alertmanager. Доставка может дублироваться при
потере подтверждения. Это не долговременная очередь событий.

Из этой папки выполните проверки без отправки сообщений в Telegram

```sh
python3 -B test_agent.py -v
docker compose run --rm --no-deps --entrypoint promtool prometheus check config /etc/prometheus/prometheus.yml
docker compose run --rm --no-deps --entrypoint amtool alertmanager check-config /etc/alertmanager/alertmanager.yml
docker run --rm --network none -v "$PWD:/tests:ro" -w /tests --entrypoint promtool prom/prometheus:v3.16.0 test rules rules.test.yml
```

Тест Xray требует локальных curl, OpenSSL и xray. Использует временный
сертификат, фиктивные данные и HTTPS на loopback. На стенде перед открытием
альфы проверьте реальный чат, остановку и возврат тестовой службы, затем
отключение домашнего канала связи при работающей внешней проверке.
