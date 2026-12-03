# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :kitsulan,
  ecto_repos: [Kitsulan.Repo],
  generators: [timestamp_type: :utc_datetime],
  # Номер узла Snowflake (0..1022, 1023 — у базы, Р313); в релизе — KITSULAN_NODE_ID, config/runtime.exs.
  node_id: 0,
  # Каталог данных инстанса: ключ Ed25519, секрет подписи. В релизе —
  # KITSULAN_DATA_DIR (том /data в Compose).
  data_dir: Path.expand("../tmp/data", __DIR__),
  # Источники точного времени для сверки часов (Р296): три разных поставщика, медиана ответивших.
  # В релизе — KITSULAN_TIME_SOURCES (`off` — не сверять), config/runtime.exs.
  time_sources: ["ru.pool.ntp.org", "time.cloudflare.com", "ntp.ix.ru"],
  # Passkey (Ш5.5): имя инстанса и страницы, с которых спрашивают ключ; в релизе — по KITSULAN_HOST и
  # KITSULAN_ORIGINS, config/runtime.exs; nil — ключей нет (инстанс по голому IP).
  passkeys: [rp_id: "localhost", origins: ["http://localhost:3000", "http://localhost:4000"]]

# Configure the endpoint
config :kitsulan, KitsulanWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    # JSON — первым: клиенты API без `Accept` или с `*/*` получают его, как раньше; браузер просит
    # `text/html` и получает страницу (`KitsulanWeb.ErrorHTML`).
    formats: [json: KitsulanWeb.ErrorJSON, html: KitsulanWeb.ErrorHTML],
    layout: false
  ],
  pubsub_server: Kitsulan.PubSub,
  live_view: [signing_salt: "VtZupI1B"]

# Стили панели администратора (Р298): Tailwind v4, классы — из шаблонов панели.
config :tailwind,
  version: "4.3.5",
  admin: [
    args: ~w(--input=assets/admin.css --output=priv/static/admin/app.css),
    cd: Path.expand("..", __DIR__)
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Кеш в памяти (Р311, `Kitsulan.Cache`): ETS с двумя поколениями, смена поколения — раз в час; пределы
# проверяются раз в 10 с.
config :kitsulan, Kitsulan.Cache.Store,
  gc_interval: :timer.hours(1),
  max_size: 200_000,
  gc_memory_check_interval: :timer.seconds(10)

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
# Опросчик `telemetry_poller` по умолчанию выключен: VM замеряет свой, в `KitsulanWeb.Telemetry`, —
# после старта Peep, чтобы первый замер не пропал (Р339).
config :telemetry_poller, :default, false

import_config "#{config_env()}.exs"
