import Config

# Force using SSL in production. This also sets the "strict-security-transport" header,
# known as HSTS. If you have a health check endpoint, you may want to exclude it below.
# Note `:force_ssl` is required to be set at compile-time.
config :kitsulan, KitsulanWeb.Endpoint,
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    exclude: [
      # Вебхук LiveKit (Ш7) приходит изнутри сети Compose по `http://core:4000`, подписанный; подписанта
      # паспортов init-контейнер Kitsunebi берёт по внутреннему адресу ядра (Kubernetes, Р344).
      paths: ["/health", "/readyz", "/livekit/webhook", "/.well-known/kitsulan-issuer"],
      hosts: ["localhost", "127.0.0.1"]
    ]
  ]

# В запросах могут быть ссылки приглашений и одноразовые коды.
config :phoenix, :logger, false

# Do not print debug messages in production
config :logger, level: :info

# Runtime production configuration, including reading
# of environment variables, is done on config/runtime.exs.
