defmodule KitsulanWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :kitsulan

  # Ядро — API без cookie и форм: сессия — токен в Authorization, тела
  # команд читает KitsulanWeb.Connect сам, поэтому ни Plug.Session, ни
  # Plug.Parsers, ни MethodOverride здесь нет. Исключение — панель
  # администратора (Р298): её cookie и формы — только в её конвейере
  # (`KitsulanWeb.Router`, `:admin`).

  socket "/admin/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [session: KitsulanWeb.Admin.Cookie.options()]],
    longpoll: false

  # Стили и скрипты панели: свои (Tailwind — `mix assets.build`) и клиент LiveView из зависимостей.
  plug Plug.Static,
    at: "/admin/assets",
    from: {:kitsulan, "priv/static/admin"},
    only: ~w(app.css app.js)

  plug Plug.Static, at: "/admin/assets", from: {:phoenix, "priv/static"}, only: ~w(phoenix.min.js)

  plug Plug.Static,
    at: "/admin/assets",
    from: {:phoenix_live_view, "priv/static"},
    only: ~w(phoenix_live_view.min.js)

  # Страница ключа доступа для приложения Tauri (Р331, `KitsulanWeb.PasskeyController`); `page.css` —
  # общий вид страниц ядра, он же у страницы ошибки (`KitsulanWeb.ErrorHTML`).
  plug Plug.Static,
    at: "/passkey",
    from: {:kitsulan, "priv/static/passkey"},
    only: ~w(passkey.js passkey.css page.css)

  plug Plug.Static,
    at: "/",
    from: :kitsulan,
    gzip: not code_reloading?,
    only: KitsulanWeb.static_paths(),
    raise_on_missing_only: code_reloading?

  # Статика инстанса (картинки эмодзи), пока её не раздаёт CDN.
  plug KitsulanWeb.StaticFiles

  if code_reloading? do
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :kitsulan
  end

  # Настоящий адрес клиента за краем (Ш7б) — до всего, что смотрит на адрес.
  plug KitsulanWeb.ClientAddress
  plug Plug.RequestId
  plug KitsulanWeb.OAuthProvider
  plug KitsulanWeb.BotAPI
  plug KitsulanWeb.IncomingWebhook
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
  # Запросы с другого адреса — веб-клиент и Tauri (Р60).
  plug KitsulanWeb.Cors
  plug KitsulanWeb.SharedTheme
  plug Plug.Head
  plug KitsulanWeb.Router
end
