defmodule Kitsulan.RateLimit do
  @moduledoc """
  Ограничение частоты в памяти узла: фиксированное окно на ключ, счётчик в
  ETS (`:ets.update_counter`, без блокировок). Процесс только владеет
  таблицей и раз в минуту выметает истёкшие окна.

  Защищает вход, восстановление и настройку инстанса от перебора. Ключи —
  по имени пользователя и по адресу клиента.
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
    now = System.monotonic_time(:millisecond)
    window = div(now, window_ms)
    window_end = (window + 1) * window_ms
    entry = {key, window}

    count = :ets.update_counter(@table, entry, {2, 1}, {entry, 0, window_end})

    if count <= limit, do: :ok, else: {:error, max(window_end - now, 1)}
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
