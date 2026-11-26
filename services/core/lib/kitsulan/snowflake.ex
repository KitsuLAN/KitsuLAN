defmodule Kitsulan.Snowflake do
  @moduledoc """
  Snowflake инстанса KitsuLAN (`docs/contracts/snowflake.md`, Р9, Р16).

      бит 63      — всегда 0
      биты 62–22  — миллисекунды от эпохи 24.12.2025 00:00 UTC (41 бит, до 30.08.2095)
      биты 21–12  — номер узла (10 бит)
      биты 11–0   — счётчик в миллисекунде (12 бит)

  Генератор без блокировок: состояние — одно 64-битное `:atomics`, в нём
  упакованы последняя выданная миллисекунда и счётчик; новое значение
  ставится через `compare_exchange`. Номер узла задаётся один раз при старте
  (`init!/1`).

  Если часы ушли назад, генератор продолжает с последней выданной
  миллисекунды и ждёт настоящего времени, только когда кончится счётчик:
  повторов не бывает, а скачок часов NTP не останавливает выдачу id.
  """

  import Bitwise

  @epoch_ms 1_766_534_400_000
  @node_bits 10
  @seq_bits 12
  @timestamp_bits 41

  @node_shift @seq_bits
  @timestamp_shift @node_bits + @seq_bits

  @max_node (1 <<< @node_bits) - 1
  @max_seq (1 <<< @seq_bits) - 1
  @max_timestamp (1 <<< @timestamp_bits) - 1

  @state_key {__MODULE__, :state}

  @type t :: non_neg_integer()

  @doc "Эпоха в миллисекундах Unix."
  @spec epoch_ms() :: non_neg_integer()
  def epoch_ms, do: @epoch_ms

  @doc "Собирает id из времени Unix в миллисекундах, номера узла и счётчика."
  @spec compose(non_neg_integer(), non_neg_integer(), non_neg_integer()) :: t()
  def compose(unix_ms, node, seq)
      when is_integer(unix_ms) and unix_ms >= @epoch_ms and unix_ms - @epoch_ms <= @max_timestamp and
             is_integer(node) and node in 0..@max_node and is_integer(seq) and seq in 0..@max_seq do
    (unix_ms - @epoch_ms) <<< @timestamp_shift ||| node <<< @node_shift ||| seq
  end

  @doc "Разбирает id на время Unix в миллисекундах, номер узла и счётчик."
  @spec parse(t()) :: %{
          unix_ms: non_neg_integer(),
          node: non_neg_integer(),
          seq: non_neg_integer()
        }
  def parse(id) when is_integer(id) and id > 0 and id < 1 <<< 63 do
    %{
      unix_ms: (id >>> @timestamp_shift) + @epoch_ms,
      node: id >>> @node_shift &&& @max_node,
      seq: id &&& @max_seq
    }
  end

  @doc """
  Готовит генератор для узла `node`. Вызывается один раз при старте
  приложения, до первого `next_id/0`.
  """
  @spec init!(non_neg_integer()) :: :ok
  def init!(node) when is_integer(node) and node in 0..@max_node do
    state = :atomics.new(1, signed: false)
    :persistent_term.put(@state_key, {state, node})
  end

  def init!(node) do
    raise ArgumentError, "номер узла Snowflake — 0..#{@max_node}, получено #{inspect(node)}"
  end

  @doc "Выдаёт следующий id узла. Никогда не возвращает 0 и не повторяется."
  @spec next_id() :: t()
  def next_id do
    {state, node} = :persistent_term.get(@state_key)
    next_id(state, node)
  end

  defp next_id(state, node) do
    last = :atomics.get(state, 1)
    last_ts = last >>> @seq_bits
    last_seq = last &&& @max_seq
    now_ts = System.os_time(:millisecond) - @epoch_ms

    cond do
      now_ts > last_ts ->
        claim(state, node, last, now_ts, 0)

      last_seq < @max_seq ->
        # Та же миллисекунда или часы ушли назад: продолжаем с последней.
        claim(state, node, last, last_ts, last_seq + 1)

      true ->
        # Счётчик миллисекунды кончился: ждём следующую.
        wait_past(last_ts)
        next_id(state, node)
    end
  end

  defp claim(state, node, last, ts, seq) when ts <= @max_timestamp do
    case :atomics.compare_exchange(state, 1, last, ts <<< @seq_bits ||| seq) do
      :ok -> ts <<< @timestamp_shift ||| node <<< @node_shift ||| seq
      _changed -> next_id(state, node)
    end
  end

  defp claim(_state, _node, _last, _ts, _seq) do
    raise "время Snowflake исчерпано: 41 бита хватает до 30.08.2095"
  end

  defp wait_past(ts) do
    if System.os_time(:millisecond) - @epoch_ms <= ts do
      Process.sleep(1)
      wait_past(ts)
    end
  end
end
