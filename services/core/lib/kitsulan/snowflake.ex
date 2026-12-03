defmodule Kitsulan.Snowflake do
  @moduledoc """
  Snowflake инстанса KitsuLAN (`docs/contracts/snowflake.md`, Р9, Р16).

      бит 63      — всегда 0
      биты 62–22  — миллисекунды от эпохи 24.12.2025 00:00 UTC (41 бит, до 30.08.2095)
      биты 21–12  — номер узла (10 бит)
      биты 11–0   — счётчик в миллисекунде (12 бит)

  Генератор без блокировок: состояние — `:atomics`, в первой ячейке
  упакованы последняя выданная миллисекунда и счётчик (новое значение
  ставится через `compare_exchange`), во второй — отметка «выдано до»
  (`Kitsulan.Snowflake.Lease`). Номер узла задаётся один раз при старте
  (`init!/1`).

  Часы ушли назад — генератор продолжает с последней выданной миллисекунды,
  а кончился её счётчик — берёт следующую, не дожидаясь часов (Р295): id
  растут и не повторяются, выдача не встаёт. Время в id тогда уходит вперёд
  настоящего на 1 мс за 4096 id, пока часы не догонят.

  Id со временем позже отметки «выдано до» не выдаются: сначала отметка
  сдвигается вперёд и записывается на диск. После перезапуска генератор
  продолжает после неё — отставшие часы не повторят выданные до сбоя id.

  Номер узла 1023 — у запасного генератора базы (Р313): id сообщения, когда
  id узла не больше последнего выданного в канале. Узел ядра с этим номером
  не стартует; выданный базой id подтягивает генератор узла (`advance_past/1`).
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

  # Запасной генератор базы (Р313): `snowflake_fallback_next` в миграции сообщений.
  @fallback_node @max_node

  @state_key {__MODULE__, :state}

  @type t :: non_neg_integer()

  @doc "Номер узла запасного генератора базы (Р313) — у узлов ядра его нет."
  @spec fallback_node() :: non_neg_integer()
  def fallback_node, do: @fallback_node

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
  приложения, до первого `next_id/0`; отметку «выдано до» ставит
  `Kitsulan.Snowflake.Lease`, без неё id не выдаются.
  """
  @spec init!(non_neg_integer()) :: :ok
  def init!(node) when is_integer(node) and node >= 0 and node < @fallback_node do
    state = :atomics.new(2, signed: false)
    :persistent_term.put(@state_key, {state, node})
  end

  def init!(node) do
    raise ArgumentError,
          "номер узла Snowflake — 0..#{@fallback_node - 1} (#{@fallback_node} — у базы, Р313), " <>
            "получено #{inspect(node)}"
  end

  @doc "Номер узла генератора (в кластере ядра — из аренды, Р342)."
  @spec node_id() :: non_neg_integer()
  def node_id, do: :persistent_term.get(@state_key) |> elem(1)

  @doc "Выдаёт следующий id узла. Никогда не возвращает 0 и не повторяется."
  @spec next_id() :: t()
  def next_id do
    {state, node} = :persistent_term.get(@state_key)
    next_id(state, node)
  end

  defp next_id(state, node) do
    last = :atomics.get(state, 1)
    last_ts = last >>> @seq_bits

    case step(last_ts, last &&& @max_seq, System.os_time(:millisecond) - @epoch_ms) do
      :wait ->
        wait_past(last_ts)
        next_id(state, node)

      {ts, seq} ->
        if ts > :atomics.get(state, 2) do
          reserve!(ts)
          next_id(state, node)
        else
          claim(state, node, last, ts, seq)
        end
    end
  end

  @doc false
  # Следующие миллисекунда и счётчик после выданных `last_ts`, `last_seq` при
  # часах `now_ts` (всё — от эпохи); `:wait` — ждать следующей миллисекунды.
  @spec step(integer(), non_neg_integer(), integer()) ::
          {non_neg_integer(), non_neg_integer()} | :wait
  def step(last_ts, last_seq, now_ts) do
    cond do
      now_ts > last_ts -> {now_ts, 0}
      # Та же миллисекунда или часы позади: продолжаем с последней.
      last_seq < @max_seq -> {last_ts, last_seq + 1}
      # Часы позади, счётчик кончился — следующая, не дожидаясь часов (Р295).
      now_ts < last_ts -> {last_ts + 1, 0}
      # Та же миллисекунда, счётчик кончился — ждём следующую.
      true -> :wait
    end
  end

  defp reserve!(ts) do
    case Kitsulan.Snowflake.Lease.reserve(ts) do
      :ok -> :ok
      {:error, reason} -> raise "Snowflake: отметку «выдано до» не записать — #{inspect(reason)}"
    end
  end

  @doc false
  # Для `Kitsulan.Snowflake.Lease` при старте: продолжать после отметки
  # `floor_ts` (мс от эпохи) — она же действующая отметка.
  @spec put_floor(non_neg_integer()) :: :ok
  def put_floor(floor_ts) do
    {state, _node} = :persistent_term.get(@state_key)
    raise_last(state, floor_ts <<< @seq_bits ||| @max_seq)
    put_reserved(floor_ts)
  end

  @doc """
  Следующие id узла — позже `id` (Р313): база выдала `id` запасным
  генератором, потому что генератор узла отстал от канала. Дальше узел снова
  выдаёт сам; время в его id опережает часы, пока они не догонят.
  """
  @spec advance_past(t()) :: :ok
  def advance_past(id) when is_integer(id) and id > 0 do
    {state, _node} = :persistent_term.get(@state_key)
    raise_last(state, (id >>> @timestamp_shift) <<< @seq_bits ||| @max_seq)
  end

  @doc """
  Рубеж (Р313): id, меньше которого — все id, уже выданные узлом, а не
  меньше — все следующие (начало миллисекунды, `compose(ms, 0, 0)`). Это
  отметка вступления в сообщество: его сообщения выдаёт его процесс, поэтому
  «до вступления» и «после» не делят одну миллисекунду — и когда генератор
  впереди часов и кладёт id подряд в одну. Цена — остаток текущей
  миллисекунды узла.
  """
  @spec fence() :: t()
  def fence do
    {state, _node} = :persistent_term.get(@state_key)
    fence(state)
  end

  defp fence(state) do
    last = :atomics.get(state, 1)
    ts = max(System.os_time(:millisecond) - @epoch_ms, (last >>> @seq_bits) + 1)

    # Последним выданным считается конец миллисекунды перед рубежом — дальше `step/3` даёт не
    # раньше рубежа.
    case :atomics.compare_exchange(state, 1, last, (ts - 1) <<< @seq_bits ||| @max_seq) do
      :ok -> ts <<< @timestamp_shift
      _changed -> fence(state)
    end
  end

  @doc false
  # Для `Kitsulan.Snowflake.Lease`: отметка записана на диск.
  @spec put_reserved(non_neg_integer()) :: :ok
  def put_reserved(reserved_ts) do
    {state, _node} = :persistent_term.get(@state_key)
    :atomics.put(state, 2, reserved_ts)
  end

  defp raise_last(state, floor) do
    last = :atomics.get(state, 1)

    if last < floor and :atomics.compare_exchange(state, 1, last, floor) != :ok,
      do: raise_last(state, floor),
      else: :ok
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
