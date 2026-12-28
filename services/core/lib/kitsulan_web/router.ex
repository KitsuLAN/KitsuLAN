defmodule KitsulanWeb.Router do
  use KitsulanWeb, :router

  pipeline :oauth do
    plug :fetch_query_params
    plug Plug.Parsers, parsers: [:urlencoded], length: 4096

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'none'; style-src 'self'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
      "cache-control" => "no-store",
      "referrer-policy" => "no-referrer"
    }
  end

  scope "/connections/oauth", KitsulanWeb do
    pipe_through :oauth
    get "/start", OAuthController, :start, log: false
    get "/callback/:provider", OAuthController, :callback, log: false
    post "/confirm", OAuthController, :confirm, log: false
  end

  # Панель администратора (Р298): страницы на сервере, cookie и формы — только здесь.
  pipeline :admin do
    plug :accepts, ["html"]
    plug Plug.Parsers, parsers: [:urlencoded], pass: ["*/*"]
    plug Plug.Session, KitsulanWeb.Admin.Cookie.options()
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {KitsulanWeb.Admin.Layouts, :root}
    plug :protect_from_forgery

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; " <>
          "connect-src 'self'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'"
    }
  end

  scope "/admin", KitsulanWeb.Admin do
    pipe_through :admin

    get "/login", SessionController, :new
    post "/login", SessionController, :create, log: false
    post "/login/code", SessionController, :code, log: false
    post "/logout", SessionController, :delete

    live_session :admin, on_mount: KitsulanWeb.Admin.Auth do
      live "/", OverviewLive
      live "/reports", ReportsLive
      live "/reports/:id", ReportLive
      live "/badges", BadgesLive
      live "/people", PeopleLive
      live "/people/:id", PersonLive
      live "/guilds", GuildsLive
      live "/guilds/:id", GuildLive
      live "/files", FilesLive
      live "/voice", VoiceLive
      live "/cluster", ClusterLive
      live "/links", LinksLive
      live "/journal", JournalLive
      live "/settings", SettingsLive
    end
  end

  # Страница ключа доступа для приложения Tauri (Р331): без cookie и форм, скрипт и стили — свои файлы
  # (`/passkey/…`, `KitsulanWeb.Endpoint`); запрос приложения — после `#`, в Referer он не уйдёт.
  # Ответ через ядро (Р334) скрипт отдаёт командой `/rpc` — отсюда `connect-src 'self'`.
  pipeline :passkey_page do
    plug :accepts, ["html"]
    plug :fetch_query_params

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; " <>
          "base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
      "referrer-policy" => "no-referrer"
    }
  end

  scope "/", KitsulanWeb do
    pipe_through :passkey_page

    get "/passkey", PasskeyController, :show
  end

  # Короткие ссылки (Р340): переадресация или страница ядра; без cookie, форм и скриптов.
  pipeline :link_page do
    plug :accepts, ["html"]

    plug :put_secure_browser_headers, %{
      "content-security-policy" =>
        "default-src 'none'; style-src 'self'; base-uri 'none'; form-action 'none'; " <>
          "frame-ancestors 'none'",
      "referrer-policy" => "no-referrer"
    }
  end

  scope "/", KitsulanWeb do
    pipe_through :link_page

    get "/d/:code", LinkController, :code
    get "/s/:code", LinkController, :short
  end

  # Служебное: жив ли инстанс и какая это сборка; готов ли он работать (Ш9б).
  scope "/", KitsulanWeb do
    get "/health", HealthController, :show
    get "/readyz", ReadyController, :show
    get "/.well-known/kitsulan", DiscoveryController, :show
    get "/.well-known/kitsulan-issuer", IssuerController, :show
  end

  # Шлюз сессии — WebSocket (docs/contracts/transport.md § 2).
  get "/gateway", KitsulanWeb.Gateway.Upgrade, []

  # Картинка своего эмодзи и стикера по id (Р292): переадресация на файл в Kitsunebi.
  get "/instance-badges/:key", KitsulanWeb.BadgeImage, []
  get "/emojis/:file", KitsulanWeb.ExpressionImage, kind: :emoji
  get "/stickers/:file", KitsulanWeb.ExpressionImage, kind: :sticker

  # Вебхук LiveKit (Ш7): кто вошёл в голосовую комнату и кто вышел.
  post "/livekit/webhook", KitsulanWeb.LiveKitWebhook, []

  # Команды контракта — протокол Connect (docs/contracts/transport.md § 1).
  forward "/rpc", KitsulanWeb.Connect,
    services: [
      KitsulanWeb.Rpc.InstanceService,
      KitsulanWeb.Rpc.IdentityService,
      KitsulanWeb.Rpc.GuildService,
      KitsulanWeb.Rpc.MessageService,
      KitsulanWeb.Rpc.ThreadService,
      KitsulanWeb.Rpc.ReleaseService,
      KitsulanWeb.Rpc.LinkService,
      KitsulanWeb.Rpc.ReportService,
      KitsulanWeb.Rpc.SettingsService,
      KitsulanWeb.Rpc.RelationshipService,
      KitsulanWeb.Rpc.DirectService,
      KitsulanWeb.Rpc.HomeService,
      KitsulanWeb.Rpc.VoiceService
    ]
end
