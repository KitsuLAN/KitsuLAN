defmodule Kitsulan.Snowflake.Lease do
  @moduledoc """
  Отметка «выдано до» генератора Snowflake (Р295): файл `snowflake_reserved_until` в каталоге
  данных ядра (`:kitsulan, :data_dir`) — время Unix в миллисекундах, десятичным числом.

  `Kitsulan.Snowflake` не выдаёт id со временем позже отметки. Дошёл до неё — просит сдвинуть:
  отметка уходит на 10 с вперёд и сначала записывается на диск (временный файл, fsync,
  переименование, fsync каталога), потом выдаётся id. Пишется только пока выдаются id — не чаще
  раза в 10 с, в простое ни разу. При старте генератор продолжает после отметки: перезапуск с
  отставшими часами (плата без часов с батарейкой, две системы на одном компьютере, ручная правка
  времени) не повторит id, выданные до сбоя.

  Записать не удалось (диск полон, только чтение) — id не выдаётся: отказ честнее возможного
  повтора. Нет файла — новый инстанс, генератор начинает с часов. Файл не разобрать — ядро не
  стартует: молча забыть отметку значило бы снова допустить повтор.

  Часы отстают от отметки больше чем на минуту — предупреждение в журнал, не чаще раза в
  10 минут: время в новых id и сообщениях опережает настоящее, пока часы не догонят.
  """

  use GenServer

  require Logger

  alias Kitsulan.Snowflake

  @file_name "snowflake_reserved_until"
  # На сколько отметка уходит вперёд выдаваемого id. Перезапуск контейнера ядра обычно дольше —
  # после него время сообщений не опережает настоящее.
  @ahead_ms 10_000
  @warn_behind_ms 60_000
  @warn_every_ms 600_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Сдвинуть отметку за `ts` (мс от эпохи Snowflake) и записать её на диск. Уже за ним — сразу
  `:ok`. Не записалась — `{:error, причина}`.
  """
  @spec reserve(non_neg_integer()) :: :ok | {:error, term()}
  def reserve(ts), do: GenServer.call(__MODULE__, {:reserve, ts})

  @doc "Путь файла отметки в каталоге данных."
  @spec path(Path.t()) :: Path.t()
  def path(data_dir), do: Path.join(data_dir, @file_name)

  # --- GenServer ---

  @impl true
  def init(nil) do
    path = path(Application.fetch_env!(:kitsulan, :data_dir))
    floor = read!(path)
    Snowflake.put_floor(floor)
    {:ok, warn_if_behind(%{path: path, reserved: floor, warned_at: nil}, floor)}
  end

  @impl true
  def handle_call({:reserve, ts}, _from, %{reserved: reserved} = state) when ts <= reserved do
    # Генератор мог начаться заново (`Snowflake.init!/1`) — отметка ему снова.
    Snowflake.put_reserved(reserved)
    {:reply, :ok, state}
  end

  def handle_call({:reserve, ts}, _from, state) do
    reserved = max(ts, now_ts()) + @ahead_ms

    case write(state.path, reserved + Snowflake.epoch_ms()) do
      :ok ->
        Snowflake.put_reserved(reserved)
        {:reply, :ok, warn_if_behind(%{state | reserved: reserved}, ts)}

      {:error, reason} = error ->
        Logger.error(
          "Snowflake: отметка «выдано до» не записана в #{state.path}: #{inspect(reason)}"
        )

        {:reply, error, state}
    end
  end

  # --- Файл ---

  # Отметка в мс от эпохи Snowflake; файла нет — 0.
  defp read!(path) do
    case File.read(path) do
      {:ok, text} ->
        case Integer.parse(String.trim(text)) do
          {unix_ms, ""} when unix_ms >= 0 ->
            max(unix_ms - Snowflake.epoch_ms(), 0)

          _ ->
            raise "#{path}: ожидалось время Unix в миллисекундах, найдено #{inspect(text)}"
        end

      {:error, :enoent} ->
        0

      {:error, reason} ->
        raise "#{path}: отметку «выдано до» не прочесть — #{inspect(reason)}"
    end
  end

  # Временный файл с fsync, переименование, fsync каталога: после сбоя питания на диске
  # либо прежняя отметка, либо новая целиком.
  defp write(path, unix_ms) do
    tmp = path <> ".tmp"

    with :ok <- write_synced(tmp, Integer.to_string(unix_ms) <> "\n"),
         :ok <- :file.rename(tmp, path),
         do: sync_dir(Path.dirname(path))
  end

  defp write_synced(path, data) do
    with {:ok, file} <- :file.open(path, [:write, :raw, :binary]) do
      result =
        with :ok <- :file.write(file, data),
             do: :file.sync(file)

      :ok = :file.close(file)
      result
    end
  end

  defp sync_dir(dir) do
    with {:ok, handle} <- :file.open(dir, [:read, :raw, :directory]) do
      result = :file.sync(handle)
      :ok = :file.close(handle)
      result
    end
  end

  # --- Предупреждение ---

  defp warn_if_behind(state, ts) do
    now = now_ts()
    behind = ts - now

    if behind > @warn_behind_ms and
         (state.warned_at == nil or now - state.warned_at >= @warn_every_ms) do
      Logger.warning(
        "Snowflake: часы отстают от выданных id на #{div(behind, 1000)} с — " <>
          "время в новых id и сообщениях опережает настоящее, пока часы не догонят. " <>
          "Проверьте синхронизацию времени на хосте."
      )

      %{state | warned_at: now}
    else
      state
    end
  end

  defp now_ts, do: System.os_time(:millisecond) - Snowflake.epoch_ms()
end
