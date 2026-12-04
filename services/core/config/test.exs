import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :kitsulan, Kitsulan.Repo,
  # Postgres из deploy/compose.dev.yaml.
  username: "kitsulan",
  password: "kitsulan",
  hostname: "localhost",
  port: String.to_integer(System.get_env("KITSULAN_PG_PORT", "5432")),
  database: "kitsulan_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

config :kitsulan, data_dir: Path.expand("../tmp/test-data", __DIR__)

# Сверка часов (Р296) в тестах — с подставным сервером времени, наружу не ходит.
config :kitsulan, time_sources: []

# «Не в сети» в тестах — сразу; пауза перед ним (Р354) — своим тестом.
config :kitsulan, presence_offline_grace_ms: 0

# Argon2 в тестах — дешёвый: проверяется логика, а не стойкость.
config :argon2_elixir, t_cost: 1, m_cost: 8

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :kitsulan, KitsulanWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "7s9i+9LbCeG+3JMnlxYj8k2KkX/hLUQj1pQ4mEWLo748Dgr09ZsNvZ/hxFwB24//",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Пределы изменяющих команд человека (Р150) в тестах не мешают: свои тесты
# ставят их сами через `:env` в контексте (GatewayHelpers.reset_runtime/1).
config :kitsulan, :command_limits,
  messages: {100_000, 1_000, 100_000},
  changes: {100_000, 1_000, 100_000}

config :kitsulan, files_release_interval_ms: nil

# Доставка новостей (Р359) — без расписания: очередь проходят тесты.
config :kitsulan, news_delivery_interval_ms: nil
config :kitsulan, thread_archive_interval_ms: nil
config :kitsulan, expiry_interval_ms: nil
config :kitsulan, message_purge_interval_ms: nil

# Голос (Ш7): ключ — свой, адреса LiveKit тесты голоса ставят сами (поддельный LiveKit), сверку
# зовут сами (`Kitsulan.Voice.reconcile_now/0`).
config :kitsulan, :voice,
  api_key: "kitsulan",
  api_secret: "test-livekit-secret-0123456789abcdef",
  reconcile_interval_ms: 3_600_000,
  probe_interval_ms: 3_600_000,
  first_check_ms: 3_600_000

# Кеш (Р311) — один на узел, а песочницы базы у параллельных тестов свои: выключен; его тесты включают на
# время (`test/kitsulan/cache_test.exs`).
config :kitsulan, Kitsulan.Cache, enabled: false
