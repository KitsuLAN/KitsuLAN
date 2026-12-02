defmodule Kitsulan.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    Kitsulan.Snowflake.init!(Application.fetch_env!(:kitsulan, :node_id))
    Kitsulan.Instance.Key.load!(Application.fetch_env!(:kitsulan, :data_dir))
    Kitsulan.Voice.Keys.load!()

    children = [
      # Отметка «выдано до» генератора id (Р295) — до всех, кто выдаёт id.
      Kitsulan.Snowflake.Lease,
      KitsulanWeb.Telemetry,
      Kitsulan.Repo,
      # Рассылка между процессами и узлами — раньше всех, кто на неё подписан (кеш, гильдии, шлюз).
      {Phoenix.PubSub, name: Kitsulan.PubSub},
      # Кеш в памяти (Р311): хранилище и его служебное состояние — до первых чтений настроек.
      Kitsulan.Cache.Store,
      Kitsulan.Cache.Keeper,
      Kitsulan.RateLimit,
      # Доверенные прокси (край, Ш7б): их имена перерешиваются.
      KitsulanWeb.ClientAddress.Proxies,
      # Код первоначальной настройки — в лог, если инстанс не настроен.
      Kitsulan.Instance.Boot,
      # Процессы гильдий: по одному на активную гильдию (Kitsulan.Guilds.Server).
      {Registry, keys: :unique, name: Kitsulan.Guilds.Registry},
      {DynamicSupervisor, name: Kitsulan.Guilds.Supervisor, strategy: :one_for_one},
      # Списки участников каналов (Kitsulan.Guilds.MemberList): запускает и
      # останавливает процесс гильдии, пока на список кто-то подписан.
      {DynamicSupervisor, name: Kitsulan.Guilds.MemberLists, strategy: :one_for_one},
      # Голос (Ш7): вызовы LiveKit в фоне, одно подключение на человека и сверка.
      {Task.Supervisor, name: Kitsulan.Voice.Tasks},
      Kitsulan.Voice,
      # Процессы личных каналов: по одному на активный канал (Kitsulan.Direct.Server).
      {Registry, keys: :unique, name: Kitsulan.Direct.Registry},
      {DynamicSupervisor, name: Kitsulan.Direct.Supervisor, strategy: :one_for_one},
      # Присутствие пользователей: рассылает статусы через процессы гильдий.
      Kitsulan.Presence,
      # Состояние сервера (Р296, Р297): часы, место на диске, бэкап — только измеряет.
      Kitsulan.Health,
      # Сборка веб-клиента на сервере (Р279): новую — всем сессиям `ClientUpdate`.
      Kitsulan.ClientBuild,
      # Уборка журнала изменений и ключей идемпотентности.
      Kitsulan.Janitor,
      # Снятие ссылок на вложения в Kitsunebi — из очереди, с повторами (Ш6а).
      Kitsulan.Files.Releaser,
      # Превью ссылок (Ш6в): ссылки сообщений разворачиваются фоном.
      {Task.Supervisor, name: Kitsulan.Messages.Embeds.Tasks},
      # Сессии шлюза: живут отдельно от соединений ради Resume.
      {Registry, keys: :unique, name: KitsulanWeb.Gateway.Registry},
      # Соединения шлюза по человеку — предел на человека (Р150).
      {Registry, keys: :duplicate, name: KitsulanWeb.Gateway.Connections},
      {DynamicSupervisor, name: KitsulanWeb.Gateway.Supervisor, strategy: :one_for_one},
      {DNSCluster, query: Application.get_env(:kitsulan, :dns_cluster_query) || :ignore},
      # Start a worker by calling: Kitsulan.Worker.start_link(arg)
      # {Kitsulan.Worker, arg},
      # Start to serve requests, typically the last entry
      KitsulanWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Kitsulan.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    KitsulanWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
