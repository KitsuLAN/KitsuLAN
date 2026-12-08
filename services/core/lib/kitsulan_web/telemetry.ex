defmodule KitsulanWeb.Telemetry do
  @moduledoc """
  Метрики ядра для Prometheus (Р339, по образцу шлюза Stoat): Peep копит события `:telemetry` в
  памяти, Prometheus забирает их с отдельного порта `KITSULAN_METRICS_PORT` (`/metrics`). Порт
  внутренний: в Compose не публикуется, край его не проксирует. Без порта метрики не отдаются.

  - **VM** — память, очереди планировщиков, число процессов.
  - **HTTP и RPC** — время по маршруту и по процедуре, ответы по статусу.
  - **База и кеш** — время запросов и ожидания пула, попадания и промахи кеша (Р311).
  - **Шлюз** — соединения и сессии, время Sync, исходы Resume.
  - **Процессы** — сообществ, личных каналов, списков участников; люди в голосе и выкинутые за
    видео сверх потолка.
  - **Кластер ядра** (Р342, Р343) — узлов, лидер ли этот, загрузка, мест отпущено при смене состава,
    мест поднято здесь, когда владелец не ответил. Метрики — у каждого узла свои.

  VM, соединения, сессии, процессы и голос замеряет свой опросчик раз в 10 с (`measure/0`), уже
  после старта Peep; опросчик `telemetry_poller` по умолчанию выключен (`config/config.exs`).
  """

  use Supervisor
  import Telemetry.Metrics

  @peep KitsulanWeb.Telemetry.Peep
  @ms [peep_bucket_calculator: KitsulanWeb.Telemetry.Buckets]

  def start_link(arg), do: Supervisor.start_link(__MODULE__, arg, name: __MODULE__)

  @impl true
  def init(_arg) do
    children =
      [
        {Peep, name: @peep, metrics: metrics()},
        {:telemetry_poller,
         name: KitsulanWeb.Telemetry.Poller,
         measurements: [
           :memory,
           :total_run_queue_lengths,
           :system_counts,
           {__MODULE__, :measure, []}
         ],
         period: 10_000}
      ] ++ listener(Application.get_env(:kitsulan, :metrics, []))

    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc false
  # `/metrics` на своём порту (`config :kitsulan, :metrics`): только он, остальное — 404.
  def listener(config) do
    case config[:port] do
      nil ->
        []

      port ->
        [
          {Bandit,
           plug: {Peep.Plug, peep_worker: @peep, on_unmatched_path: :halt},
           scheme: :http,
           ip: Keyword.get(config, :ip, {127, 0, 0, 1}),
           port: port,
           startup_log: false}
        ]
    end
  end

  def metrics do
    [
      # VM
      last_value("vm.memory.total", unit: :byte, description: "Память VM, байт"),
      last_value("vm.memory.processes", unit: :byte, description: "Память процессов, байт"),
      last_value("vm.memory.binary", unit: :byte, description: "Память двоичных данных, байт"),
      last_value("vm.memory.ets", unit: :byte, description: "Память таблиц ETS, байт"),
      last_value("vm.total_run_queue_lengths.total", description: "Очереди планировщиков"),
      last_value("vm.total_run_queue_lengths.cpu", description: "Очереди планировщиков CPU"),
      last_value("vm.total_run_queue_lengths.io", description: "Очереди планировщиков IO"),
      last_value("vm.system_counts.process_count", description: "Процессов в VM"),
      last_value("vm.system_counts.atom_count", description: "Атомов в VM"),
      last_value("vm.system_counts.port_count", description: "Портов в VM"),

      # HTTP и RPC
      distribution("phoenix.router_dispatch.stop.duration",
        tags: [:route],
        unit: {:native, :millisecond},
        reporter_options: @ms,
        description: "Время ответа по маршруту, мс"
      ),
      counter("phoenix.router_dispatch.exception.count",
        tags: [:route],
        description: "Упавшие запросы по маршруту"
      ),
      distribution("kitsulan.rpc.stop.duration",
        tags: [:procedure],
        unit: {:native, :millisecond},
        reporter_options: @ms,
        description: "Время команды RPC, мс"
      ),
      counter("kitsulan.rpc.stop.count",
        tags: [:procedure, :status],
        description: "Команды RPC по процедуре и статусу HTTP"
      ),

      # База и кеш
      distribution("kitsulan.repo.query.total_time",
        unit: {:native, :millisecond},
        reporter_options: @ms,
        description: "Время запроса к базе, мс"
      ),
      distribution("kitsulan.repo.query.queue_time",
        unit: {:native, :millisecond},
        reporter_options: @ms,
        description: "Ожидание соединения с базой, мс"
      ),
      counter("kitsulan.cache.hit.count", tags: [:kind], description: "Попадания в кеш"),
      counter("kitsulan.cache.miss.count", tags: [:kind], description: "Промахи кеша"),
      distribution("kitsulan.cache.load.duration",
        tags: [:kind],
        unit: {:native, :millisecond},
        reporter_options: @ms,
        description: "Загрузка в кеш, мс"
      ),

      # Шлюз
      last_value("kitsulan.gateway.connections", description: "Соединения шлюза"),
      last_value("kitsulan.gateway.sessions", description: "Сессии шлюза, с ждущими Resume"),
      distribution("kitsulan.gateway.sync.stop.duration",
        unit: {:native, :millisecond},
        reporter_options: @ms,
        description: "Sync: сессия и снимок Ready, мс"
      ),
      counter("kitsulan.gateway.resume.count",
        tags: [:result],
        description: "Resume: ok, invalid_seq, invalid"
      ),
      sum("kitsulan.gateway.frame_out.bytes",
        tags: [:kind],
        unit: :byte,
        description: "Байты кадров шлюза клиентам, по видам (у события — вид события)"
      ),
      counter("kitsulan.gateway.frame_out.count",
        tags: [:kind],
        description: "Кадры шлюза клиентам, по видам"
      ),
      sum("kitsulan.gateway.frame_in.bytes",
        tags: [:kind],
        unit: :byte,
        description: "Байты кадров клиентов шлюзу, по видам"
      ),
      counter("kitsulan.gateway.frame_in.count",
        tags: [:kind],
        description: "Кадры клиентов шлюзу, по видам"
      ),

      # Процессы и голос
      last_value("kitsulan.processes.guilds", description: "Процессы сообществ"),
      last_value("kitsulan.processes.direct", description: "Процессы личных каналов"),
      last_value("kitsulan.processes.member_lists", description: "Процессы списков участников"),
      last_value("kitsulan.voice.participants", description: "Подключений к голосу"),
      counter("kitsulan.voice.video_over_ceiling.count",
        tags: [:source],
        description: "Выкинуты из голоса за видео сверх потолка"
      ),

      # Кластер ядра (Р342, Р343)
      last_value("kitsulan.cluster.members", description: "Узлов в кластере ядра"),
      last_value("kitsulan.cluster.leader", description: "Этот узел — лидер (1) или нет (0)"),
      last_value("kitsulan.cluster.load", description: "Загрузка узла: очереди на единицу веса"),
      sum("kitsulan.cluster.handoff.count", description: "Мест отпущено к новым владельцам"),
      counter("kitsulan.cluster.owner_fallback.count",
        description: "Владелец не ответил — место поднято здесь"
      )
    ]
  end

  @doc false
  # Замер опросчика. Упавший замер опросчик выбрасывает насовсем, поэтому до старта процесса или
  # без ответа — `nil`, его Peep пропускает.
  def measure do
    :telemetry.execute(
      [:kitsulan, :gateway],
      %{
        connections: registry_count(KitsulanWeb.Gateway.Connections),
        sessions: registry_count(KitsulanWeb.Gateway.Registry)
      },
      %{}
    )

    :telemetry.execute(
      [:kitsulan, :processes],
      %{
        guilds: registry_count(Kitsulan.Guilds.Registry),
        direct: registry_count(Kitsulan.Direct.Registry),
        member_lists: children(Kitsulan.Guilds.MemberLists)
      },
      %{}
    )

    :telemetry.execute([:kitsulan, :voice], %{participants: voice_participants()}, %{})

    if Process.whereis(Kitsulan.Cluster) do
      info = Kitsulan.Cluster.node_info()

      :telemetry.execute(
        [:kitsulan, :cluster],
        %{
          members: length(Kitsulan.Cluster.members()),
          leader: if(Kitsulan.Cluster.leader?(), do: 1, else: 0),
          load: info.load
        },
        %{}
      )
    end
  end

  defp registry_count(name), do: if(Process.whereis(name), do: Registry.count(name))

  defp children(name),
    do: if(Process.whereis(name), do: DynamicSupervisor.count_children(name).active)

  defp voice_participants do
    if Process.whereis(Kitsulan.Voice), do: Kitsulan.Voice.participants()
  catch
    :exit, _ -> nil
  end
end

defmodule KitsulanWeb.Telemetry.Buckets do
  @moduledoc "Границы гистограмм времени, мс: от 1 мс до 10 с."
  use Peep.Buckets.Custom,
    buckets: [1, 2.5, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10_000]
end
