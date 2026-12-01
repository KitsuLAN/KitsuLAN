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
    clients_sent_now: "Клиентам ушло: сборка %{build}, сразу."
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
