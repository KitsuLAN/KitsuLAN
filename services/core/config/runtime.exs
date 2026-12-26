import Config

privacy = System.get_env("KITSULAN_PRIVACY", "standard")

unless privacy in ["development", "standard", "strict"] do
  raise "KITSULAN_PRIVACY: development, standard или strict"
end

config :kitsulan, privacy: privacy

profile = System.get_env("KITSULAN_RESOURCE_PROFILE", "standard")

unless profile in ["standard", "alpha"],
  do: raise("KITSULAN_RESOURCE_PROFILE: standard или alpha")

config :kitsulan, resource_profile: profile

case Integer.parse(System.get_env("KITSULAN_GROUP_DM_LIMIT", "10")) do
  {count, ""} when count in 3..50 -> config :kitsulan, group_dm_limit: count
  _ -> raise "KITSULAN_GROUP_DM_LIMIT — от 3 до 50 участников, включая владельца"
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/kitsulan start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :kitsulan, KitsulanWeb.Endpoint, server: true
end

config :kitsulan, KitsulanWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# Метрики для Prometheus (Р339, `KitsulanWeb.Telemetry`): `/metrics` на своём порту. В контейнере —
# на всех адресах сети Compose (наружу порт не публикуется), вне его — только локально.
case System.get_env("KITSULAN_METRICS_PORT", "") |> String.trim() do
  "" ->
    :ok

  port ->
    config :kitsulan, :metrics,
      port: String.to_integer(port),
      ip: if(config_env() == :prod, do: {0, 0, 0, 0, 0, 0, 0, 0}, else: {127, 0, 0, 1})
end

# Пусто — не задан: в кластере ядра (Р342) номер тогда берётся арендой в базе.
node_id =
  case System.get_env("KITSULAN_NODE_ID", "") |> String.trim() do
    "" -> nil
    text -> String.to_integer(text)
  end

if node_id, do: config(:kitsulan, node_id: node_id)

# Кластер ядра (Р342): включён, если задан KITSULAN_CLUSTER_COOKIE — им же rel/env.sh.eex включает
# распределённый Erlang. Номер узла Snowflake тогда — аренда в базе (KITSULAN_NODE_ID — только этот
# номер); роли — `gateway` (соединения клиентов) и `places` (сообщества и личные каналы), по умолчанию
# обе; вес — доля мест узла, по умолчанию из ядер и памяти.
if String.trim(System.get_env("KITSULAN_CLUSTER_COOKIE", "")) != "" do
  roles =
    case System.get_env("KITSULAN_NODE_ROLES", "") |> String.split(",", trim: true) do
      [] ->
        [:gateway, :places]

      names ->
        for name <- names, name = String.trim(name), name != "" do
          if name in ~w(gateway places),
            do: String.to_atom(name),
            else: raise("KITSULAN_NODE_ROLES — gateway и/или places, получено: #{name}")
        end
        |> Enum.uniq()
        |> Enum.sort()
    end

  weight =
    case System.get_env("KITSULAN_NODE_WEIGHT", "") |> String.trim() do
      "" ->
        nil

      text ->
        case Integer.parse(text) do
          {weight, ""} when weight in 1..1000 -> weight
          _ -> raise "KITSULAN_NODE_WEIGHT — число от 1 до 1000, получено: #{text}"
        end
    end

  config :kitsulan, :cluster,
    enabled: true,
    roles: roles,
    weight: weight,
    node_id: node_id
end

# Адрес статики (CDN) для GetInstanceInfo.static_url; пусто — статику раздаёт
# само ядро (KitsulanWeb.StaticFiles).
static_url =
  "KITSULAN_STATIC_URL" |> System.get_env("") |> String.trim() |> String.trim_trailing("/")

if static_url != "" and not String.match?(static_url, ~r{^https?://[^/]}) do
  raise "KITSULAN_STATIC_URL — адрес вида https://cdn.example, получено: #{static_url}"
end

config :kitsulan, static_url: static_url

# Номер раздаваемой сборки веб-клиента (Р279): `kitsulan-build.json` из каталога клиента краю, ядру — на
# чтение; нет — клиентам не с чем сравнить свою сборку.
config :kitsulan,
  client_build_file: System.get_env("KITSULAN_CLIENT_BUILD_FILE"),
  # Без общего с краем каталога (Kubernetes, Р344) — адрес файла сборки у края.
  client_build_url: System.get_env("KITSULAN_CLIENT_BUILD_URL")

# Адрес узла Kitsunebi — вложения (Ш6а, GetInstanceInfo.files_url); пусто —
# вложений на инстансе нет. Kitsunebi должен доверять ключу инстанса:
# KITSUNEBI_TRUSTED_ISSUERS = Kitsulan.Files.issuer().
files_url =
  "KITSULAN_FILES_URL" |> System.get_env("") |> String.trim() |> String.trim_trailing("/")

if files_url != "" and not String.match?(files_url, ~r{^https?://[^/]}) do
  raise "KITSULAN_FILES_URL — адрес вида https://files.example, получено: #{files_url}"
end

# В адресном ключе конечный срок кодируется секундами Unix (u32).
swarm_pass_days =
  case Integer.parse(System.get_env("KITSULAN_SWARM_PASS_DAYS", "0")) do
    {days, ""} when days >= 0 ->
      if days > 0 and System.system_time(:second) + days * 86_400 > 0xFFFFFFFF,
        do: raise("KITSULAN_SWARM_PASS_DAYS — срок не помещается в адресный ключ")

      days

    _ ->
      raise "KITSULAN_SWARM_PASS_DAYS — целое число дней, 0 означает до отзыва"
  end

config :kitsulan,
  swarm_pass_days: swarm_pass_days,
  files_url: files_url,
  # Адрес узла для запросов самого ядра (в Compose — по имени сервиса).
  files_internal_url:
    "KITSULAN_FILES_INTERNAL_URL"
    |> System.get_env("")
    |> String.trim()
    |> String.trim_trailing("/"),
  # Куда положить `iss` ключа инстанса для Kitsunebi; пусто — никуда.
  issuer_file: System.get_env("KITSULAN_ISSUER_FILE")

# Сверка часов (Р296): источники точного времени через запятую (`host` или `host:port`); пусто — по
# умолчанию из config.exs, `off` — не сверять.
case "KITSULAN_TIME_SOURCES" |> System.get_env("") |> String.trim() do
  "" ->
    :ok

  value when value in ["off", "false", "0"] ->
    config :kitsulan, time_sources: []

  value ->
    sources = value |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
    config :kitsulan, time_sources: sources
end

# Голос (Ш7): LiveKit. Внутренний адрес — для Server API ядра, внешний — сигналинг для клиентов
# (`ws://` или `wss://`); без них голос выключен. Ключ — свой (`…_API_KEY` и `…_API_SECRET`) или
# файл ключей, общий с LiveKit: его ядро создаёт само (`Kitsulan.Voice.Keys`). Потолки голоса и
# видео — настройки инстанса в панели администратора (Р323).
voice =
  for {env, key, kind} <- [
        {"KITSULAN_LIVEKIT_URL", :url, :url},
        {"KITSULAN_LIVEKIT_PUBLIC_URL", :public_url, :url},
        {"KITSULAN_LIVEKIT_API_KEY", :api_key, :string},
        {"KITSULAN_LIVEKIT_API_SECRET", :api_secret, :string},
        {"KITSULAN_LIVEKIT_KEYS_FILE", :keys_file, :string}
      ],
      value = System.get_env(env, "") |> String.trim(),
      value != "" do
    case kind do
      :url ->
        if not String.match?(value, ~r{^(https?|wss?)://[^/]}),
          do: raise("#{env} — адрес вида http://livekit:7880, получено: #{value}")

        {key, String.trim_trailing(value, "/")}

      :string ->
        {key, value}

      :integer ->
        case Integer.parse(value) do
          {number, ""} when number >= 0 -> {key, number}
          _ -> raise "#{env} — число, получено: #{value}"
        end
    end
  end

if voice != [], do: config(:kitsulan, :voice, voice)

# Удаление учётной записи (Р287): через сколько часов после запроса она станет надгробием; до срока
# вход отменяет удаление. По умолчанию — 14 дней, как у Fluxer.
with value when value not in [nil, ""] <- System.get_env("KITSULAN_ACCOUNT_DELETION_GRACE_HOURS") do
  case Integer.parse(String.trim(value)) do
    {hours, ""} when hours >= 0 -> config :kitsulan, account_deletion_grace_hours: hours
    _ -> raise "KITSULAN_ACCOUNT_DELETION_GRACE_HOURS — часы, получено: #{value}"
  end
end

# Край (Ш7б, Р264): от кого верить адресу клиента в `X-Real-IP` — адреса, сети или имена служб
# Compose через запятую (`edge`). Пусто — никому: адрес — сам источник соединения.
case System.get_env("KITSULAN_TRUSTED_PROXIES", "") |> String.split(",", trim: true) do
  [] -> :ok
  proxies -> config :kitsulan, trusted_proxies: Enum.map(proxies, &String.trim/1)
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :kitsulan, Kitsulan.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  # Секрет подписи: из SECRET_KEY_BASE или из файла в каталоге данных
  # инстанса. Файла нет — создаём при первом запуске, чтобы инстанс
  # поднимался одной командой без ручной генерации секретов.
  data_dir = System.get_env("KITSULAN_DATA_DIR", "/data")
  config :kitsulan, data_dir: data_dir
  secret_key_base_path = Path.join(data_dir, "secret_key_base")

  # Узлы кластера ядра в общем томе (Р342) стартуют разом: файл ставится жёсткой ссылкой, которая не
  # перезаписывает существующий, — секрет у всех один (`Kitsulan.FileOnce`, здесь — без модулей ядра).
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      case File.read(secret_key_base_path) do
        {:ok, secret} ->
          String.trim(secret)

        {:error, :enoent} ->
          secret = 64 |> :crypto.strong_rand_bytes() |> Base.encode64(padding: false)
          File.mkdir_p!(data_dir)
          tmp = "#{secret_key_base_path}.#{System.unique_integer([:positive])}.tmp"
          File.write!(tmp, secret)
          File.chmod!(tmp, 0o600)

          try do
            case :file.make_link(tmp, secret_key_base_path) do
              :ok -> secret
              {:error, :eexist} -> secret_key_base_path |> File.read!() |> String.trim()
            end
          after
            File.rm(tmp)
          end
      end

  host = System.get_env("PHX_HOST") || "localhost"

  config :kitsulan, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # Passkey (Ш5.5, Р29): RP ID — имя инстанса, ключ привязан к нему; по голому IP ключей нет. Страницы,
  # с которых спрашивают ключ, — сам инстанс и `KITSULAN_ORIGINS` (веб-клиент на своём адресе).
  passkey_origins =
    System.get_env("KITSULAN_ORIGINS", "")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)

  config :kitsulan,
         :passkeys,
         (case :inet.parse_address(String.to_charlist(host)) do
            {:ok, _ip} ->
              nil

            {:error, _} ->
              [rp_id: host, origins: Enum.uniq(["https://#{host}" | passkey_origins])]
          end)

  config :kitsulan, KitsulanWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :kitsulan, KitsulanWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :kitsulan, KitsulanWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end

config :kitsulan, :gif_sources,
  klipy: System.get_env("KITSULAN_KLIPY_KEY"),
  giphy: System.get_env("KITSULAN_GIPHY_PUBLIC_KEY"),
  extra: System.get_env("KITSULAN_GIF_SOURCES")

config :kitsulan, :directory_origins, System.get_env("KITSULAN_DIRECTORY_ORIGINS", "")
config :kitsulan, :connection_providers, System.get_env("KITSULAN_CONNECTION_PROVIDERS", "")

# Р399. Если делегирование не настроено, возвращаем корень текущего origin.
case System.get_env("KITSULAN_DISCOVERY_URL", "") do
  "" ->
    :ok

  address ->
    case URI.new(address) do
      {:ok,
       %URI{scheme: "https", host: host, userinfo: nil, query: nil, fragment: nil, port: port}}
      when host not in [nil, ""] and port in 1..65535 ->
        config :kitsulan, discovery_url: String.trim_trailing(address, "/")

      _ ->
        raise "KITSULAN_DISCOVERY_URL — нужен адрес HTTPS без учётных данных, запроса и фрагмента"
    end
end

# Explicit socket-only installations predate the host policy.
media_socket = System.get_env("KITSULAN_MEDIA_SOCKET")
default_mode = if media_socket in [nil, ""], do: "off", else: "normal"

media_filter_mode =
  case System.get_env("KITSULAN_MEDIA_FILTER", default_mode) do
    "off" -> :off
    "normal" -> :normal
    "strict" -> :strict
    _ -> raise "KITSULAN_MEDIA_FILTER — допустимы off, normal, strict"
  end

config :kitsulan, media_socket: media_socket, media_filter_mode: media_filter_mode
