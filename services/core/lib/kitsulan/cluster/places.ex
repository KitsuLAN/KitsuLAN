defmodule Kitsulan.Cluster.Places do
  @moduledoc """
  Места кластера ядра (Р342) — процессы сообществ и личных каналов на узлах-владельцах.

  - `at_owner/4` выполняет поиск или запуск процесса места на узле-владельце ключа и возвращает его
    pid: дальше вызовы идут прямо в процесс, где бы он ни жил. Владелец не отвечает (ушёл, а состав
    ещё не обновился) — здесь: короткое пересечение двух процессов места безопасно, порядок записей
    держит база (Р311).
  - `Handoff` — состав сменился: процессы, чей владелец теперь другой узел, уходят (`:handoff`).
    Сессии переподписываются к новому владельцу, голос возвращает сверка, как после перезапуска.
    Оставшиеся заново заявляют свои голосовые подключения владельцам учёта (`:reclaim`, Р343).
  """

  require Logger

  alias Kitsulan.Cluster

  @timeout_ms 5_000

  @doc "`apply(module, fun, args)` на узле-владельце `key`; он этот — здесь же."
  @spec at_owner(term(), module(), atom(), list()) :: term()
  def at_owner(key, module, fun, args) do
    case Cluster.owner(key) do
      owner when owner == node() ->
        apply(module, fun, args)

      owner ->
        try do
          :erpc.call(owner, module, fun, args, @timeout_ms)
        rescue
          error in ErlangError ->
            Logger.warning(
              "кластер: #{owner} не отвечает для #{inspect(key)} — здесь: #{inspect(error.original)}"
            )

            :telemetry.execute([:kitsulan, :cluster, :owner_fallback], %{count: 1}, %{})

            apply(module, fun, args)
        end
    end
  end

  defmodule Handoff do
    @moduledoc "Процессы мест, которые после смены состава кластера больше не свои, уходят (Р342)."
    use GenServer

    require Logger

    alias Kitsulan.Cluster

    @places [
      {Kitsulan.Guilds.Registry, :guild},
      {Kitsulan.Direct.Registry, :direct}
    ]

    def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

    @impl true
    def init(nil) do
      Phoenix.PubSub.subscribe(Kitsulan.PubSub, Cluster.topic())
      {:ok, nil}
    end

    @impl true
    def handle_info({:cluster_changed, _members}, state) do
      moved =
        for {registry, kind} <- @places,
            {id, pid} <- Registry.select(registry, [{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}]),
            reduce: 0 do
          count ->
            if Cluster.owner?({kind, id}) do
              send(pid, :reclaim)
              count
            else
              send(pid, :handoff)
              count + 1
            end
        end

      if moved > 0 do
        Logger.info("кластер: #{moved} мест уходят к новым владельцам")
        :telemetry.execute([:kitsulan, :cluster, :handoff], %{count: moved}, %{})
      end

      {:noreply, state}
    end

    def handle_info(_message, state), do: {:noreply, state}
  end
end
