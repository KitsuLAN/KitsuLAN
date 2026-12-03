defmodule Kitsulan.RateLimit do
  @moduledoc """
  Ограничение частоты в памяти узла, без блокировок; процесс только владеет
  таблицей ETS и раз в минуту выметает истёкшие записи.

  * `hit/3` — фиксированное окно на ключ (`:ets.update_counter`): вход,
    восстановление и настройка инстанса против перебора, по имени и адресу.
  * `allow/4` — ведро с запасом (GCRA: одно число на ключ, замена
    сравнением): изменяющие команды человека (Р150) — ровный темп и
    короткий всплеск, например досылка офлайн-очереди.
  """

  use GenServer

  @table __MODULE__
  @sweep_ms 60_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Отмечает попытку. `:ok` — в пределах `limit` за `window_ms`;
  `{:error, retry_after_ms}` — предел исчерпан до конца окна.
  """
  @spec hit(term(), pos_integer(), pos_integer()) :: :ok | {:error, pos_integer()}
  def hit(key, limit, window_ms) do
    hit_here(key, limit, window_ms)
  end

  @doc """
  Как `hit/3`, но одно окно на весь кластер ядра (Р343): счёт — у узла-владельца ключа. Защитные
  пределы (вход, восстановление, пароль): на N узлах иначе было бы N попыток вместо одной. Владелец
  не ответил — здесь.
  """
  @spec hit_shared(term(), pos_integer(), pos_integer()) :: :ok | {:error, pos_integer()}
  def hit_shared(key, limit, window_ms) do
    case Kitsulan.Cluster.owner({:rate_limit, key}, :any) do
      owner when owner == node() ->
        hit_here(key, limit, window_ms)

      owner ->
        try do
          :erpc.call(owner, __MODULE__, :hit_here, [key, limit, window_ms], 2_000)
        rescue
          ErlangError -> hit_here(key, limit, window_ms)
        end
    end
  end

  @doc false
  def hit_here(key, limit, window_ms) do
    now = System.monotonic_time(:millisecond)

    # Монотонное время BEAM обычно отрицательное, а `div` округляет к нулю: окно уехало бы на
    # целую длину вперёд и «повторите через» вышло бы до двух окон. Номер окна — с округлением вниз.
    window = Integer.floor_div(now, window_ms)
    window_end = (window + 1) * window_ms
    entry = {key, window}

    count = :ets.update_counter(@table, entry, {2, 1}, {entry, 0, window_end})

    if count <= limit, do: :ok, else: {:error, max(window_end - now, 1)}
  end

  @doc """
  Ведро с запасом: в среднем `count` за `per_ms`, подряд — до `burst`.
  `:ok` — можно; `{:error, retry_after_ms}` — когда освободится место.
  """
  @spec allow(term(), pos_integer(), pos_integer(), pos_integer()) ::
          :ok | {:error, pos_integer()}
  def allow(key, count, per_ms, burst) do
    interval = max(div(per_ms, count), 1)
    tolerance = interval * (burst - 1)
    row = {:bucket, key}
    now = System.monotonic_time(:millisecond)

    # Запись — {ключ, теоретическое время следующего, оно же срок}: когда
    # оно прошло, ведро полно и запись можно вымести.
    case :ets.lookup(@table, row) do
      [] ->
        tat = now + interval

        if :ets.insert_new(@table, {row, tat, tat}),
          do: :ok,
          else: allow(key, count, per_ms, burst)

      [{^row, stored, _expires}] ->
        tat = max(stored, now)

        if tat - now > tolerance do
          {:error, tat - now - tolerance}
        else
          next = tat + interval
          spec = [{{row, stored, :_}, [], [{{{:const, row}, next, next}}]}]

          # Другой процесс успел раньше — посчитать заново.
          if :ets.select_replace(@table, spec) == 1,
            do: :ok,
            else: allow(key, count, per_ms, burst)
        end
    end
  end

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    schedule_sweep()
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    now = System.monotonic_time(:millisecond)
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:<, :"$1", now}], [true]}])
    schedule_sweep()
    {:noreply, state}
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, @sweep_ms)
end
