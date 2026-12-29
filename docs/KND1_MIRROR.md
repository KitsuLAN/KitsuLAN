# KND1 на зеркале KitsuLAN

В узле с коммита `3ca25d0cdaec814c5af154bb242d6537dbb901ab` доступен режим
`KITSUNEBI_UPDATE_MIRROR=apply-only`. Он разрешает применение KND1 и отключает
генерацию на всём узле. У источника оставьте обработчик и режим 0.
Для узла, совмещающего обе роли, используйте режим 1. В старой версии
значение apply-only отключает применение, поэтому сначала обновите узел.

## Повтор пилота

Используйте [инструкцию стенда](../tools/mirror-pilot/README.md) с новой
ревизией узла и `PILOT_APPLY_ONLY=1`. Стенд проверяет настройки из окружения.
Для проверки кода выхода обработчика отдельно включите `PILOT_PROFILE=1`.
Для исходного прогона оставьте прежний стенд и ревизии без изменений.

В успешных delta-проходах проверьте код выхода apply 0, отсутствие загрузки
целого пакета, совпадение итоговых байтов, пустой список артефактов на чистом
зеркале и unusable_bytes, равный нулю. Проверьте прежние сценарии отказов и
отзыва. Сравните отдельно ms и tail_ms. Замеры до исправления не характеризуют
новый режим.

## Опциональный Compose

Для обычного источника используйте [встроенную сборку и админку](../deploy/README.md#knd1).
Инструкция ниже предназначена для внешнего обработчика и конфигурации зеркала.
Явно подключённый обработчик имеет приоритет над встроенным. У источника
с внешним обработчиком прежнее поведение сохраняется до первого изменения
настройки в панели. Режим `apply-only` имеет приоритет над настройкой в индексе.


Базовый Compose уже закрепляет подходящий узел. На Linux с архитектурой
контейнера и совместимой glibc соберите обработчик из ревизии в release.json.
Из корня KitsuLAN с соседним репозиторием kitsunebi-core выполните

```sh
set -eu
rev=$(python3 -c 'import json; print(json.load(open("release.json"))["kitsunebi-core"]["revision"])')
src=$(mktemp -d)
git -C ../kitsunebi-core archive "$rev" | tar -xf - -C "$src"
(cd "$src/http" && cargo build --release --locked -p kitsunebi-delta --bin kn-update-worker)
export KITSUNEBI_WORKER_PATH=/opt/kitsunebi/kn-update-worker
sudo install -D -m 755 "$src/http/target/release/kn-update-worker" "$KITSUNEBI_WORKER_PATH"
```

Убедитесь, что пользователь 999 может исполнить файл. На выделенном зеркале
задайте проверенный публичный ключ издателя и адрес источника. Пример
требует замены ключа и домена.

```sh
export KITSUNEBI_FOLLOW='kitsulan:<hex публичного ключа>@https://chat.example/files'
export KITSUNEBI_UPDATE_MIRROR=apply-only
docker compose -f deploy/compose.yaml -f deploy/compose.knd1.yaml config --quiet
docker compose -f deploy/compose.yaml -f deploy/compose.knd1.yaml up -d --no-build --no-deps kitsunebi
```

Команда предполагает уже собранный образ текущей версии через deploy/build.sh.
На источнике вместо подписки задайте KITSUNEBI_UPDATE_MIRROR=0 и уберите
KITSUNEBI_FOLLOW. Для обеих ролей на одном узле укажите режим 1 и подписку.
Сохраните настройки для следующих запусков и подключайте оба файла Compose.
По умолчанию KITSUNEBI_UPDATE_CACHE_BYTES задаёт 1 ГиБ кеша,
KITSUNEBI_UPDATE_WORK_BYTES — 8 ГиБ рабочего места,
KITSUNEBI_UPDATE_TIMEOUT_MS — 600 000 мс на операцию.

Файл подключается только для чтения. Проверка config не запускает обработчик.
При недоступности патча остаётся полная загрузка. Для отключения расширения
пересоздайте сервис с базовым compose.yaml. При этом также остановится
подписка из дополнительного файла, ранее полученные файлы останутся.
