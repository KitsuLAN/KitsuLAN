defmodule Kitsulan.Cluster do
  @moduledoc """
  Кластер ядра (Р342): несколько машин исполняют одно ядро и складывают мощность. Узлы — не копии
  друг друга: каждое сообщество и личный канал живёт на одном узле-владельце, память и процессор
  узлов складываются. Любой узел принимает любой запрос и передаёт его владельцу, поэтому и реплики
  за балансировщиком (Kubernetes) работают тем же кодом.

  - **Включается** переменной `KITSULAN_CLUSTER_COOKIE` (её же берёт `rel/env.sh.eex` для
    распределённого Erlang). Узлы находят друг друга по DNS (`DNS_CLUSTER_QUERY`, `DNSCluster`): в
    Compose — имя службы, в Kubernetes — headless Service. Без кластера узел один, и всё здесь
    сводится к нему самому.
  - **Состав** — группы `:pg` области `#{inspect(:kitsulan_cluster)}`: готовый узел вступает в группу
    `{:member, роли, вес}` (`Kitsulan.Cluster.Member`, последним в дереве приложения) и выходит
    первым при остановке. Ушёл узел — `:pg` сам убирает его из групп.
  - **Роли** (`KITSULAN_NODE_ROLES`, по умолчанию обе): `gateway` — принимает соединения клиентов,
    `places` — держит процессы сообществ и личных каналов.
  - **Вес** (`KITSULAN_NODE_WEIGHT`, по умолчанию — из ядер и памяти, в контейнере — из его
    пределов): доля мест, которую узел берёт. Плата на 1 ГБ — 1, сервер на 16 ГБ и 8 ядер — 8.
  - **Владелец** ключа (`owner/1`) — взвешенное rendezvous-хеширование по узлам с ролью `places`:
    все узлы считают одинаково без общего реестра, а приход или уход узла переносит только его долю.
  - **Лидер** — наименьший по имени узел: у него одиночные работы (сверка голоса, уборка).
  - **Фоновая работа** (превью ссылок) — на наименее загруженный узел (`least_loaded/0`): узлы раз в
    5 с рассылают свою загрузку — очереди планировщиков на единицу веса.

  Состав меняется — местная рассылка `{:cluster_changed, состав}` в теме `cluster` (`Phoenix.PubSub`).
  """

  use GenServer

  import Bitwise, only: [<<<: 2]

  require Logger

  @scope :kitsulan_cluster
  @members {__MODULE__, :members}
  @topic "cluster"
  @load_topic "cluster:load"
  @loads :kitsulan_cluster_loads
  @load_ms 5_000
  @all_roles [:gateway, :places]

  @typedoc "Узел кластера: имя, вес и роли."
  @type member :: %{node: node(), weight: pos_integer(), roles: [atom()]}

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Область `:pg` кластера: процесс в дереве приложения."
  def pg_child_spec, do: %{id: @scope, start: {:pg, :start_link, [@scope]}}

  @doc "Тема `Phoenix.PubSub` для `{:cluster_changed, состав}` (местная рассылка)."
  def topic, do: @topic

  # --- Настройки узла ---

  @doc "Кластер включён (`KITSULAN_CLUSTER_COOKIE`)."
  @spec enabled?() :: boolean()
  def enabled?, do: Keyword.get(config(), :enabled, false)

  @doc "Роли этого узла."
  @spec roles() :: [atom()]
  def roles, do: Keyword.get(config(), :roles, @all_roles)

  @spec role?(atom()) :: boolean()
  def role?(role), do: role in roles()

  @doc "Вес этого узла: задан — он, иначе из ядер и памяти."
  @spec weight() :: pos_integer()
  def weight, do: Keyword.get(config(), :weight) || auto_weight()

  defp config, do: Application.get_env(:kitsulan, :cluster, [])

  # Меньшее из ядер и целых гигабайт памяти, не меньше 1: процессам сообществ нужны и то и другое.
  defp auto_weight,
    do: max(1, min(System.schedulers_online(), div(memory_bytes(), 1_073_741_824)))

  # Предел контейнера (cgroup v2, затем v1) и память машины — меньшее; не узнать — 1 ГБ.
  defp memory_bytes do
    limit =
      read_bytes("/sys/fs/cgroup/memory.max") ||
        read_bytes("/sys/fs/cgroup/memory/memory.limit_in_bytes")

    case {limit, meminfo()} do
      {nil, nil} -> 1_073_741_824
      {nil, machine} -> machine
      {limit, nil} -> limit
      {limit, machine} -> min(limit, machine)
    end
  end

  # Без предела cgroup пишет `max` или число около 2^63.
  defp read_bytes(path) do
    with {:ok, text} <- File.read(path),
         {bytes, _} when bytes > 0 and bytes < 1 <<< 60 <- Integer.parse(String.trim(text)) do
      bytes
    else
      _ -> nil
    end
  end

  defp meminfo do
    with {:ok, text} <- File.read("/proc/meminfo"),
         [_, kb] <- Regex.run(~r/^MemTotal:\s+(\d+) kB/m, text) do
      String.to_integer(kb) * 1024
    else
      _ -> nil
    end
  end

  # --- Состав ---

  @doc "Узлы кластера по имени; до вступления — этот узел один."
  @spec members() :: [member()]
  def members, do: :persistent_term.get(@members, nil) || [self_member()]

  defp self_member, do: %{node: node(), weight: weight(), roles: roles()}

  @doc """
  Узел-владелец ключа (`{:guild, id}`, `{:direct, id}`, `{:user, id}`) среди узлов с ролью `role`
  (по умолчанию `places`; `:any` — среди всех), с которыми есть связь: упавший узел перестаёт быть владельцем сразу, не
  дожидаясь, пока `:pg` уберёт его из состава. Таких нет — этот узел.
  """
  @spec owner(term(), atom()) :: node()
  def owner(key, role \\ :places) do
    connected = [node() | Node.list()]

    case for(
           member <- members(),
           role == :any or role in member.roles,
           member.node in connected,
           do: member
         ) do
      [] -> node()
      candidates -> owner_among(key, candidates)
    end
  end

  @doc false
  # Владелец ключа среди узлов `candidates` (не пустых) — чистая функция для тестов.
  @spec owner_among(term(), [member()]) :: node()
  def owner_among(_key, [only]), do: only.node
  def owner_among(key, candidates), do: Enum.max_by(candidates, &score(&1, key)).node

  @doc "Этот узел — владелец ключа."
  @spec owner?(term(), atom()) :: boolean()
  def owner?(key, role \\ :places), do: owner(key, role) == node()

  # Взвешенное rendezvous-хеширование: у каждого узла своё число для ключа, выигрывает большее;
  # вес растягивает шансы. `phash2` одинаков на всех машинах и версиях Erlang.
  @hash_range 4_294_967_296
  defp score(%{node: node, weight: weight}, key) do
    u = (:erlang.phash2({node, key}, @hash_range) + 1) / (@hash_range + 1)
    -weight / :math.log(u)
  end

  @doc "Лидер — наименьший по имени узел кластера: у него одиночные работы."
  @spec leader() :: node()
  def leader, do: members() |> Enum.map(& &1.node) |> Enum.min()

  @spec leader?() :: boolean()
  def leader?, do: leader() == node()

  @doc """
  Наименее загруженный узел кластера для фоновой работы: по последним рассылкам загрузки не старше
  трёх периодов; о других не знаем — этот.
  """
  @spec least_loaded() :: node()
  def least_loaded do
    fresh_after = System.monotonic_time(:millisecond) - 3 * @load_ms
    connected = Node.list()

    others =
      for %{node: node} <- members(),
          node in connected,
          [{^node, load, at}] <- [safe_lookup(node)],
          at >= fresh_after,
          do: {node, load}

    [{node(), own_load()} | others] |> Enum.min_by(&elem(&1, 1)) |> elem(0)
  end

  defp safe_lookup(node) do
    if :ets.whereis(@loads) == :undefined, do: [], else: :ets.lookup(@loads, node)
  end

  # Очереди планировщиков на единицу веса: сколько работы ждёт на долю мощности узла.
  defp own_load, do: (:erlang.statistics(:total_run_queue_lengths) + 1) / weight()

  @doc """
  Сведения об этом узле для панели (страница «Кластер», Р343): роли, вес, загрузка, номер
  Snowflake, места, сессии и соединения шлюза, память.
  """
  @spec node_info() :: map()
  def node_info do
    %{
      node: node(),
      roles: roles(),
      weight: weight(),
      load: own_load(),
      snowflake: Kitsulan.Snowflake.node_id(),
      guilds: Registry.count(Kitsulan.Guilds.Registry),
      direct: Registry.count(Kitsulan.Direct.Registry),
      sessions: Registry.count(KitsulanWeb.Gateway.Registry),
      connections: Registry.count(KitsulanWeb.Gateway.Connections),
      memory: :erlang.memory(:total),
      schedulers: System.schedulers_online()
    }
  end

  @doc "Сведения обо всех узлах кластера: не ответивший — с `:unreachable`."
  @spec nodes_info() :: [map()]
  def nodes_info do
    nodes = Enum.map(members(), & &1.node)

    nodes
    |> :erpc.multicall(__MODULE__, :node_info, [], 3_000)
    |> Enum.zip(nodes)
    |> Enum.map(fn
      {{:ok, info}, _node} -> info
      {_error, node} -> %{node: node, unreachable: true}
    end)
  end

  @doc "Узлы кластера, кроме этого: для рассылок `:erpc.multicall/4`."
  @spec others() :: [node()]
  def others, do: for(%{node: node} <- members(), node != node(), do: node)

  # --- Процесс ---

  @impl true
  def init(nil) do
    if enabled?() and not Node.alive?() do
      raise "кластер: задан KITSULAN_CLUSTER_COOKIE, но распределённый Erlang не включён " <>
              "(rel/env.sh.eex: RELEASE_DISTRIBUTION=name)"
    end

    {ref, _groups} = :pg.monitor_scope(@scope)
    :ets.new(@loads, [:named_table, :protected, :set, read_concurrency: true])
    Phoenix.PubSub.subscribe(Kitsulan.PubSub, @load_topic)
    Process.send_after(self(), :share_load, @load_ms)
    {:ok, %{ref: ref}, {:continue, :refresh}}
  end

  @impl true
  def handle_continue(:refresh, state), do: {:noreply, refresh(state)}

  @impl true
  def handle_info({ref, kind, _group, _pids}, %{ref: ref} = state) when kind in [:join, :leave],
    do: {:noreply, refresh(state)}

  # Своя загрузка — всем узлам; одиночному узлу рассылать некому.
  def handle_info(:share_load, state) do
    Process.send_after(self(), :share_load, @load_ms)

    if others() != [],
      do:
        Phoenix.PubSub.broadcast_from(
          Kitsulan.PubSub,
          self(),
          @load_topic,
          {:load, node(), own_load()}
        )

    {:noreply, state}
  end

  def handle_info({:load, node, load}, state) do
    :ets.insert(@loads, {node, load, System.monotonic_time(:millisecond)})
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp refresh(state) do
    members =
      for {:member, roles, weight} = group <- :pg.which_groups(@scope),
          pid <- :pg.get_members(@scope, group),
          uniq: true,
          do: %{node: node(pid), weight: weight, roles: roles}

    members = members |> Enum.uniq_by(& &1.node) |> Enum.sort_by(& &1.node)
    previous = :persistent_term.get(@members, nil)

    if members != [] and members != previous do
      :persistent_term.put(@members, members)

      if enabled?() do
        Logger.info(
          "кластер: #{length(members)} " <>
            Enum.map_join(
              members,
              ", ",
              &"#{&1.node} (вес #{&1.weight}, #{Enum.join(&1.roles, "+")})"
            )
        )
      end

      Phoenix.PubSub.local_broadcast(Kitsulan.PubSub, @topic, {:cluster_changed, members})
    end

    state
  end

  defmodule Member do
    @moduledoc """
    Вступление узла в кластер (Р342): последний процесс дерева приложения — узел объявляет себя,
    когда всё остальное уже запущено, и выходит первым при остановке (`:pg` убирает ушедший процесс).

    В кластере — тёплое вступление (Р355, `Kitsulan.Cluster.Warmup`): узел вступает, когда связался с
    соседями из DNS и получил их отметки присутствия; до этого мест он не берёт (владелец — среди
    вступивших), а `/readyz` отвечает `joining`. Без кластера — сразу.
    """
    use GenServer

    require Logger

    alias Kitsulan.Cluster.Warmup

    @joined {__MODULE__, :joined}
    @tick_ms 200

    def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

    @doc "Выйти из кластера заранее — перед остановкой узла (`Kitsulan.Cluster.Drain`, Р343)."
    def leave, do: GenServer.call(__MODULE__, :leave)

    @doc "Узел вступил в состав кластера (Р355); без кластера — сразу при запуске."
    @spec joined?() :: boolean()
    def joined?, do: :persistent_term.get(@joined, false)

    @impl true
    def init(nil) do
      state = %{
        group: {:member, Kitsulan.Cluster.roles(), Kitsulan.Cluster.weight()},
        stage: :connect,
        started: now(),
        sync_since: nil
      }

      if Kitsulan.Cluster.enabled?() do
        send(self(), :warm)
        {:ok, state}
      else
        {:ok, join(state)}
      end
    end

    @impl true
    def handle_info(:warm, %{stage: stage} = state) when stage in [:connect, :sync] do
      connect_waited = now() - state.started
      missing = Warmup.missing_peers()

      # Связь есть со всеми или ждать её больше нечего — сверка присутствия со связанными.
      connected? = missing == [] or connect_waited >= Warmup.connect_ms()
      lagging = if connected?, do: Warmup.lagging_peers(), else: []
      sync_since = state.sync_since || if(connected?, do: now())
      sync_waited = if sync_since, do: now() - sync_since, else: 0

      case Warmup.decide(missing, lagging, connect_waited, sync_waited) do
        :join ->
          {:noreply, join(state)}

        stage ->
          Process.send_after(self(), :warm, @tick_ms)
          {:noreply, %{state | stage: stage, sync_since: sync_since}}
      end
    end

    def handle_info(_message, state), do: {:noreply, state}

    @impl true
    def handle_call(:leave, _from, state) do
      if state.stage == :joined, do: :pg.leave(:kitsulan_cluster, state.group, self())
      :persistent_term.put(@joined, false)
      {:reply, :ok, %{state | stage: :left}}
    end

    defp join(state) do
      :ok = :pg.join(:kitsulan_cluster, state.group, self())
      :persistent_term.put(@joined, true)

      if Kitsulan.Cluster.enabled?(),
        do: Logger.info("кластер: узел вступил за #{now() - state.started} мс")

      %{state | stage: :joined}
    end

    defp now, do: System.monotonic_time(:millisecond)
  end

  defmodule Drain do
    @moduledoc """
    Плавная остановка узла (Р343): последний процесс дерева приложения — при остановке (SIGTERM,
    `docker stop`, раскатка в Kubernetes) уходит первым. Узел выходит из кластера, и остальные
    забирают его места — свои процессы мест он отпускает сам (`Kitsulan.Cluster.Places.Handoff`);
    клиентам — кадр `Reconnect` с разбросом паузы: они переподключаются к другим узлам сразу, а не
    по пропущенному пульсу, и не все разом. Сессии шлюза узла не переезжают: на другом узле клиент
    получит отказ в Resume и быстро синхронизируется заново.
    """
    use GenServer

    require Logger

    @settle_ms 1_000
    @spread_ms 3_000
    @flush_ms 500

    def child_spec(arg),
      do: %{id: __MODULE__, start: {__MODULE__, :start_link, [arg]}, shutdown: 10_000}

    def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

    @impl true
    def init(nil) do
      Process.flag(:trap_exit, true)
      {:ok, nil}
    end

    @impl true
    def terminate(_reason, _state) do
      if Kitsulan.Cluster.others() != [] do
        Kitsulan.Cluster.Member.leave()
        Process.sleep(@settle_ms)
      end

      connections =
        KitsulanWeb.Gateway.Connections
        |> Registry.select([{{:_, :"$1", :_}, [], [:"$1"]}])
        |> Enum.uniq()

      for pid <- connections, do: send(pid, {:drain, :rand.uniform(@spread_ms)})

      if connections != [] do
        Logger.info("узел останавливается: #{length(connections)} соединений переподключатся")
        Process.sleep(@flush_ms)
      end

      :ok
    end
  end
end
