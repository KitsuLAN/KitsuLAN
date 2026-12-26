# Б5 · Повторная проверка перед бетой · 26 декабря 2026

**Решение — оставить Alpha 3.** Этот прогон проверяет код и контракты.
Для объявления паритета нужен сквозной прогон на общей сборке, для беты
также нужны результаты закрытой альфы и нагрузочной проверки.

## Что запущено

- Цель — [Fluxer от 16 декабря](https://github.com/fluxerapp/fluxer/tree/f10acbd29c3c987278cf8de975635f8102a11add).
  Основа — KitsuLAN `d8ec0a52`, 0.8.0.0755 Alpha 3. При повторе ядро
  включало локальные исправления ниже. Веб-клиент без изменений.
- Для сквозного прогона закреплены Kitsunebi `beacd5f76c9ab076f31add3cd365fe0d131db57b`
  и kitsunebi-core `61646dd6fc423abc39668f10b4c6968fd47ef59f`.
  Локальные тесты используют также подмены внешних сервисов. Предыдущий
  [прогон галерей](PARITY_UI.md) на fresh 754 учитывается отдельно.
- Первый полный прогон ядра — 977 из 979, два отказа. Миграции загрузок
  ботов использовали SQL в `change`. После перехода на `up/down` на отдельной
  тестовой БД откатили миграции с 20261226090000 по 20261226070000
  включительно и применили заново. Это проверка схемы на тестовой БД.
  Откат удаляет таблицы предварительных загрузок, для рабочего узла
  требуется штатное восстановление данных по [А3](ALPHA_PLAN.md).
- В журнале сообщества отсутствовали решения по командам управляемых
  ролей ботов. Добавлены создание, изменение прав и удаление в транзакции
  установки или снятия. Автоматическое удаление роли при удалении приложения
  записывается от сервера. Проверены порядок записей, цели и авторы.
- Веб-клиент — 62 теста, TypeScript без ошибок. Проверены вызовы через
  `probe.cjs` и изменения 12 PR через `ui.py`. В [Б1](PARITY_B1.md) удалено
  устаревшее исключение для PUT и DELETE состава группы. 85 имён с пробелами
  по методам распределены по 17 группам. Проверка маршрута не подтверждает
  полную совместимость API.

## Результат повтора

Ядро — 979 из 979, исключены три теста. Для каждой строки ниже в прогоне
прошли связанные наборы тестов. Средний столбец задаёт критерий приёмки
при повторе на fresh. **Все строки ожидают сквозного подтверждения на одной
сборке.** Некоторые действия, например предупреждение перед открытием URL,
нужно проверить в интерфейсе дополнительно к тесту ядра.

## 31 исходный сценарий

| Пункт | Роль, действие и ожидаемый результат | Прошедшие наборы |
|---|---|---|
| 1.1 | Редактор публикует новость, подписчик отписывается. Новые записи после отписки не приходят. | [news_flow](../services/core/test/kitsulan_web/rpc/news_flow_test.exs) |
| 1.2 | Автор закрытой ветки меняет состав. Поиск и архив учитывают доступ участника. | [thread_flow](../services/core/test/kitsulan_web/thread_flow_test.exs), [thread_archive](../services/core/test/kitsulan_web/thread_archive_test.exs) |
| 1.3 | Автор создаёт пост с файлом и тегом. Участник видит непрочитанное, находит пост и открывает архив. | [forum_channel](../services/core/test/kitsulan_web/forum_channel_test.exs), [attachment_flow](../services/core/test/kitsulan_web/rpc/attachment_flow_test.exs) |
| 1.4 | Участник открывает локальную и внешнюю ссылки. Адрес соответствует настройке, перед переходом видно предупреждение. | [link_channel](../services/core/test/kitsulan_web/link_channel_test.exs) |
| 1.5 | Получатель сохраняет закладку и читает упоминания во второй сессии. Лимит и список доставленных упоминаний соблюдаются. | [message_inbox](../services/core/test/kitsulan_web/message_inbox_test.exs) |
| 1.6 | Участник закрепляет диалоги. Вторая сессия сохраняет порядок после нового сообщения. | [direct](../services/core/test/kitsulan_web/direct_test.exs) |
| 1.7 | Автор пишет себе. Заметки синхронизируются, посторонним недоступны, вызова нет. | [direct](../services/core/test/kitsulan_web/direct_test.exs) |
| 1.8 | Модератор очищает канал. Закрепления по умолчанию остаются, ветки не затрагиваются. | [bulk_messages](../services/core/test/kitsulan_web/bulk_messages_test.exs) |
| 2.1 | Администратор меняет роль и отзывает доступ к журналу. Изменения видны только уполномоченным. | [audit_trail](../services/core/test/kitsulan_web/audit_trail_test.exs), [audit_log_read](../services/core/test/kitsulan_web/audit_log_read_test.exs), [bot_api](../services/core/test/kitsulan_web/bot_api_test.exs) |
| 2.2 | Модератор задаёт санкции. Временные ограничения истекают, удаление при бане учитывает период. | [member_timeout](../services/core/test/kitsulan_web/member_timeout_test.exs), [ban_extras](../services/core/test/kitsulan_web/ban_extras_test.exs), [temporary_membership](../services/core/test/kitsulan_web/temporary_membership_test.exs) |
| 2.3 | Владелец включает ограничения входа и истории. Участник видит сообщения от порога и только соответствующие файлы. | [guild_verification](../services/core/test/kitsulan_web/guild_verification_test.exs), [guild_second_factor](../services/core/test/kitsulan_web/guild_second_factor_test.exs), [guild_visit](../services/core/test/kitsulan_web/guild_visit_test.exs), [attachment_flow](../services/core/test/kitsulan_web/rpc/attachment_flow_test.exs) |
| 2.4 | Участник подаёт жалобу. Администратор видит обращение, заявитель скрыт от адресата. | [report_flow](../services/core/test/kitsulan_web/rpc/report_flow_test.exs) |
| 2.5 | Слушатель поднимает руку и принимает приглашение. Микрофон доступен после согласия, уход спикера не завершает непустую трибуну. | [voice](../services/core/test/kitsulan_web/voice_test.exs) |
| 2.6 | Владелец меняет порядок ролей, проверяет источник входа, переносит эмодзи и стикеры и создаёт сообщество из шаблона. | [guild_management](../services/core/test/kitsulan_web/guild_management_test.exs), [profile_image](../services/core/test/kitsulan_web/rpc/profile_image_test.exs), [guild_template](../services/core/test/kitsulan_web/guild_template_test.exs) |
| 2.7 | Гость посещает сообщество и перезагружает страницу. Один визит на 24 часа, история до семи дней, скрытые каналы исключены. | [guild_visit](../services/core/test/kitsulan_web/guild_visit_test.exs), [visit-history](../clients/desktop/scripts/visit-history.test.mjs) |
| 3.1 | Пользователь меняет разрешения ЛС и звонков, блокирует контакт. Доставка и голосовая активность учитывают правила. | [friends](../services/core/test/kitsulan_web/friends_test.exs), [member_dms_disabled](../services/core/test/kitsulan_web/member_dms_disabled_test.exs), [direct_call](../services/core/test/kitsulan_web/direct_call_test.exs) |
| 3.2 | Владелец ограничивает аудиторию профиля. У постороннего скрыты детали и баннеры, сохраняются общие связи. | [friends](../services/core/test/kitsulan_web/friends_test.exs), [profile_image](../services/core/test/kitsulan_web/rpc/profile_image_test.exs), [badges](../services/core/test/kitsulan_web/admin/badges_test.exs) |
| 3.3 | Участник переподключается без повтора звука и отзывает опубликованную тему. Ссылка перестаёт работать. | [entrance_sounds](../services/core/test/kitsulan_web/rpc/entrance_sounds_test.exs), [shared_themes](../services/core/test/kitsulan_web/rpc/shared_themes_test.exs) |
| 3.4 | Участник сохраняет медиа, удаляет оригинал и ищет GIF. Копия и локальный поиск остаются доступны. | [attachment_flow](../services/core/test/kitsulan_web/rpc/attachment_flow_test.exs) |
| 3.5 | Пользователь подтверждает домен и внешнюю привязку. Видимость включается отдельно. Публичный TXT ещё нужен. | [domain_connection](../services/core/test/kitsulan_web/domain_connection_test.exs), [oauth_connection](../services/core/test/kitsulan_web/oauth_connection_test.exs) |
| 4.1 | Пользователь разрешает восстановление, входит с нового IP. Проверка почты не снимает MFA. | [email](../services/core/test/kitsulan_web/email_test.exs) |
| 4.2 | Владелец разрешает вход через конкретную привязку OIDC. Сохраняются местные дополнительные проверки. | [sso_login](../services/core/test/kitsulan_web/sso_login_test.exs) |
| 4.3 | Участник отключает аккаунт и возвращается после подтверждения. Проверяются владение и границы выгрузки. | [self_service](../services/core/test/kitsulan_web/self_service_test.exs) |
| 4.4 | Получатель меняет приватность по устройствам. Отметка отправителя скрывает содержимое. Доставка вне клиента требует устройств. | [web_push](../services/core/test/kitsulan_web/web_push_test.exs), [web-push](../clients/desktop/scripts/web-push.test.mjs) |
| 4.5 | Пользователь выбирает ключ или TOTP. Резервный код одноразовый. PIN и отмену проверить с физическим ключом. | [passkey_flow](../services/core/test/kitsulan_web/rpc/passkey_flow_test.exs), [totp_flow](../services/core/test/kitsulan_web/rpc/totp_flow_test.exs) |
| 5.1 | Интеграция шлёт карточку и файл в открытую ветку. Перевыпуск закрывает старый секрет. Журнал прокси проверить отдельно. | [incoming_webhook](../services/core/test/kitsulan_web/incoming_webhook_test.exs) |
| 5.2 | Управляющий меняет права бота. REST и Gateway ограничены ролью и согласием, повтор событий и отзыв OAuth проверяются отдельно. | [bot_api](../services/core/test/kitsulan_web/bot_api_test.exs), [bot_gateway](../services/core/test/kitsulan_web/bot_gateway_test.exs), [oauth_provider](../services/core/test/kitsulan_web/oauth_provider_test.exs) |
| 5.3 | Владелец подаёт заявку, администратор одобряет. Участник видит разрешённый предпросмотр, партнёр не получает каналы. | [directory](../services/core/test/kitsulan_web/rpc/directory_test.exs), [directory_peers](../services/core/test/kitsulan_web/rpc/directory_peers_test.exs) |
| 6.1 | Участник входит с двух устройств. Лимит действует, после выхода слот освобождается. | [voice](../services/core/test/kitsulan_web/voice_test.exs) |
| 6.2 | Участник меняет регион для обоих. Повторная смена недоступна 30 секунд. | [direct_call](../services/core/test/kitsulan_web/direct_call_test.exs) |
| 6.3 | Зритель открывает превью. Нужны просмотр и подключение, зашифрованное превью доступно только внутри звонка. | [voice](../services/core/test/kitsulan_web/voice_test.exs), [voice_e2e](../services/core/test/kitsulan_web/voice_e2e_test.exs) |

## Дополнения Б1–Б4

| Пункт | Роль, действие и ожидаемый результат | Прошедшие наборы |
|---|---|---|
| 1.9 | Автор ответа меняет решение об упоминании. Адресат получает только запрошенное уведомление. | [message_inbox](../services/core/test/kitsulan_web/message_inbox_test.exs) |
| 1.10 | Участник закрывает диалог. При повторном открытии история сохраняется, вторая сессия синхронизирована. | [direct](../services/core/test/kitsulan_web/direct_test.exs) |
| 1.11а | Владелец добавляет друга и выходит. Граница истории фиксируется при добавлении, владение переходит старшему участнику. | [friends](../services/core/test/kitsulan_web/friends_test.exs) |
| 1.11б | Участник читает сообщения группы и скачивает файл. После исключения доступ через сервер закрыт. | [friends](../services/core/test/kitsulan_web/friends_test.exs), [attachment_flow](../services/core/test/kitsulan_web/rpc/attachment_flow_test.exs) |
| 1.11в | Инициатор выбирает адресатов звонка. Блокировка отключает участника, уход последнего завершает звонок. | [direct_call](../services/core/test/kitsulan_web/direct_call_test.exs) |
| 1.12 | Пользователь выключает индикаторы. Счётчики скрыты, позиция чтения не меняется. | [settings](../services/core/test/kitsulan_web/settings_test.exs) |
| 2.3.2 | Автор отправляет непроверенное вложение. При сбое фильтра остаётся предупреждение. | [attachment_flow](../services/core/test/kitsulan_web/rpc/attachment_flow_test.exs) |
| 3.1.6 | Участник запрещает ЛС ботов. Обмен прекращается, собственная история остаётся. | [bot_api](../services/core/test/kitsulan_web/bot_api_test.exs), [bot_gateway](../services/core/test/kitsulan_web/bot_gateway_test.exs) |
| 6.4 | Получатель впервые открывает ЛС при тихом звонке. Состояние появляется без звонка, подключение доступно. | [direct_call](../services/core/test/kitsulan_web/direct_call_test.exs), [call-start](../clients/desktop/scripts/call-start.test.mjs) |
| #4377 | Пользователь проходит области клавиатурой. Новые сообщения объявляются без повторов. Речь проверить отдельно. | [message-announcer](../clients/desktop/scripts/message-announcer.test.mjs) |
| #4514 | Пользователь листает чат от края. Галерея не перехватывается. Телефон и PWA ещё нужны. | [mobile-chat-pager](../clients/desktop/scripts/mobile-chat-pager.test.mjs) |
| #4745 | Пользователь меняет системный шрифт. Проверить отрисовку на Windows и в Tauri. | [app-font](../clients/desktop/scripts/app-font.test.mjs) |
| #4730 | Получатель открывает десятую плитку и листает до двадцатой. Сетка не сжимается, скрытые картинки пропускаются. | [link_preview_flow](../services/core/test/kitsulan_web/rpc/link_preview_flow_test.exs), [social-gallery](../clients/desktop/scripts/social-gallery.test.mjs) |

## Как повторить

Из корня репозитория с соседним клоном Fluxer, установленными зависимостями
и локальным тестовым PostgreSQL. `MIX_TEST_PARTITION` задаёт суффикс отдельной
базы. Если она уже используется, выбрать другой суффикс.

```sh
python3 -B tools/parity/audit.py --check
node tools/parity/probe.cjs
python3 -B tools/parity/ui.py --client d8ec0a52
(cd clients/desktop && node --test scripts/*.test.mjs && node_modules/.bin/tsc --noEmit)
(cd services/core && MIX_TEST_PARTITION=b5check mix test --seed 0 --trace)
```

## Следующий прогон

1. Собрать ядро и клиент из одной чистой ревизии с исправлениями. Записать
   версию каждого компонента по факту развёртывания. Сначала проверить
   журнал ролей бота и первое открытие ЛС при тихом звонке с LiveKit.
2. По строкам таблицы записать результат и ссылку на обезличенный протокол
   этой сборки. Дополнить сценариями [интерфейса](PARITY_UI.md), включая
   #4610, #4574, #4567, #4535, #4406, #4356, #4674 и #4718.
3. Оставить открытыми до фактической проверки публичный TXT, доставку
   и приватность push, реальные браузеры, устройства и физический ключ.
   Для выпуска отдельно требуются [А11](ALPHA_PLAN.md), обратная связь
   альфы и [72 часа А10](BETA_PLAN.md).
