defmodule KitsulanWeb.Admin.Text do
  @moduledoc """
  Строки панели администратора (Р298) — все в одном месте: панель пока русская, а перевод потом —
  вторая такая таблица, а не поиск по шаблонам. `t(:ключ)` и `t(:ключ, имя: значение)` — подстановка
  `%{имя}`.
  """

  @strings %{
    # Общее
    title: "Панель администратора",
    skip_to_content: "К содержимому",
    open_menu: "Открыть меню",
    close_menu: "Закрыть меню",
    logout: "Выйти",
    nav_server: "Сервер",
    nav_overview: "Обзор",
    nav_people: "Люди",
    check_now: "Проверить сейчас",
    checking: "Проверяю…",
    never: "не было",
    yes: "да",
    no: "нет",

    # Вход
    login_title: "Вход в панель",
    login_intro: "Учётная запись администратора этого сервера — та же, что в клиенте.",
    username: "Имя пользователя",
    password: "Пароль",
    sign_in: "Войти",
    code_title: "Код из приложения",
    code_intro: "Введите код из приложения-аутентификатора или код восстановления.",
    code: "Код",
    confirm: "Подтвердить",
    session_expired: "Сессия панели закончилась — войдите снова.",

    # Статусы проверок
    status_ok: "в порядке",
    status_skewed: "часы расходятся",
    status_low: "мало места",
    status_failed: "не удался",
    status_stale: "давно не было",
    status_unknown: "неизвестно",
    status_off: "выключено",
    status_available: "отвечает",
    status_unavailable: "не отвечает",

    # Обзор
    overview_title: "Обзор",
    overview_intro: "Состояние сервера «%{name}». Страница обновляется сама.",
    clock_title: "Часы",
    clock_intro: "Сверка с источниками точного времени, раз в час.",
    clock_offset: "Расхождение",
    clock_behind: "отстают на %{ms} мс",
    clock_ahead: "спешат на %{ms} мс",
    clock_sources: "Источники",
    disk_title: "Место на диске",
    disk_intro: "Диск каталога данных ядра, раз в 10 минут.",
    disk_free: "Свободно",
    disk_free_value: "%{free} ГиБ из %{total} (%{percent}%)",
    backup_title: "Бэкап",
    backup_intro: "Служба backup: бэкап, проверка хранилища, пробное восстановление.",
    backup_off: "Бэкап не включён — раздел «Бэкап» в deploy/README.md.",
    backup_last: "Последний удачный",
    backup_attempt: "Последняя попытка",
    backup_check: "Проверка хранилища",
    backup_read_check: "Чтение данных",
    backup_restore_check: "Пробное восстановление",
    backup_problem: "Что не так",
    files_title: "Файлы — Kitsunebi",
    voice_title: "Голос — LiveKit",
    service_off: "Служба не настроена.",
    checked_at: "Проверено",
    server_title: "Сервер",
    version: "Версия",
    commit: "Коммит",
    commit_time: "Время коммита",
    built_at: "Собрано",
    dirty: "Незакоммиченные правки",
    registration: "Регистрация",
    registration_open: "открыта",
    registration_invite_only: "по приглашению",
    registration_closed: "закрыта",
    numbers_title: "Числа",
    users: "Люди",
    users_deactivated: "%{count} отключено",
    admins: "Администраторы",
    devices: "Устройства в сети",
    guilds: "Сообщества",
    clients_title: "Веб-клиент",
    clients_intro:
      "Сборка веб-клиента на сервере. Клиентам можно предложить обновиться или обновить их сразу.",
    clients_build: "Сборка",
    clients_unknown: "Сборка не известна: нет kitsulan-build.json (KITSULAN_CLIENT_DIR).",
    clients_offer: "Предложить обновиться",
    clients_now: "Обновить сразу",
    clients_now_confirm: "Все открытые клиенты перезагрузятся. Продолжить?",
    clients_sent: "Клиентам ушло: сборка %{build}.",
    clients_sent_now: "Клиентам ушло: сборка %{build}, сразу.",

    # Люди
    people_title: "Люди",
    people_intro: "Люди сервера: поиск по началу имени, карточка человека, отключение и сессии.",
    people_search: "Имя начинается с",
    people_more: "Показать ещё",
    people_empty: "Никого не нашлось.",
    col_person: "Человек",
    col_marks: "Пометки",
    col_devices: "Устройства",
    col_last_seen: "Последний вход",
    col_created: "Создан",
    mark_admin: "администратор",
    mark_disabled: "отключён",
    mark_deleting: "удаляется",
    mark_deleted: "удалён",
    mark_you: "вы",
    mark_totp: "код из приложения",
    back_to_people: "Люди",
    person_not_found: "Такого человека нет.",
    account_title: "Учётная запись",
    user_id: "Id",
    created: "Создана",
    last_seen: "Последний вход",
    totp: "Вход с кодом из приложения",
    server_admin: "Администратор сервера",
    account_state: "Состояние",
    state_active: "действует",
    state_disabled: "отключена с %{date}",
    state_deleting: "будет удалена %{date}",
    state_deleted: "удалена",
    devices_title: "Устройства",
    devices_intro: "Действующие сессии, свежие первыми.",
    devices_empty: "Сессий нет.",
    device_name: "Название",
    device_kind: "Клиент",
    device_version: "Версия",
    device_seen: "Последний раз",
    kind_desktop: "компьютер",
    kind_web: "браузер",
    kind_mobile: "телефон",
    kind_bot: "бот",
    kind_unspecified: "не указан",
    guilds_title: "Сообщества",
    guilds_empty: "Ни в одном сообществе.",
    guild_owner: "владелец",
    joined: "вступил %{date}",
    actions_title: "Действия",
    actions_intro: "Каждое действие попадает в журнал инстанса с пометкой «панель».",
    reason: "Причина для журнала (необязательно)",
    deactivate: "Отключить учётную запись",
    deactivate_confirm:
      "Человек не сможет войти, все его сессии закроются. Данные и сообщества останутся. Отключить?",
    deactivate_hint:
      "Вход закрыт, все сессии и сокеты обрываются; сообщения и участие в сообществах остаются.",
    reactivate: "Включить учётную запись",
    close_sessions: "Закрыть все сессии",
    close_sessions_confirm: "Все устройства человека выйдут; войти можно снова. Закрыть?",
    close_sessions_self_confirm: "Вы закроете и эту панель — придётся войти снова. Закрыть?",
    deactivated: "Учётная запись отключена.",
    reactivated: "Учётная запись включена.",
    sessions_closed: "Сессии закрыты: %{count}.",
    cli_title: "Только на сервере",
    cli_intro:
      "Эти действия панель не делает: с угнанной учётной записью администратора ими захватили бы остальных. Команды — в терминале сервера.",
    cli_grant: "Сделать администратором",
    cli_revoke: "Снять администратора",
    cli_reset: "Сбросить доступ (код восстановления на сутки)"
  }

  @doc "Строка по ключу."
  @spec t(atom()) :: String.t()
  def t(key), do: Map.fetch!(@strings, key)

  @doc "Строка по ключу с подстановкой `%{имя}`."
  @spec t(atom(), keyword()) :: String.t()
  def t(key, bindings) do
    Enum.reduce(bindings, t(key), fn {name, value}, text ->
      String.replace(text, "%{#{name}}", to_string(value))
    end)
  end
end
