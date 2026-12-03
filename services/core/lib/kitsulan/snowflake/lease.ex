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

  **Номер узла.** Здесь же генератор получает номер узла (`Snowflake.init!/1`): без кластера — из
  окружения (`KITSULAN_NODE_ID`, по умолчанию 0), отметка — в файле. В кластере ядра (Р342) номер —
  аренда в базе (`cluster_nodes`): узел берёт свободный или свой прежний (по имени узла), продлевает
  аренду раз в 10 с, а отметка «выдано до» пишется в ту же строку. Номер переходит к другой машине
  вместе с отметкой: новый хозяин продолжает после неё, сколько бы ни расходились их часы. Аренда
  вышла, пока база недоступна, — не беда: отметку без аренды не сдвинуть, а за старую узел не выдаёт.
  """

  use GenServer

  require Logger

  alias Kitsulan.{Repo, Snowflake}

  @file_name "snowflake_reserved_until"
  # Аренда номера узла в кластере: срок и продление.
  @lease_s 30
  @renew_ms 10_000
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
    {backend, node_id, floor} =
      if Kitsulan.Cluster.enabled?() do
        {node_id, floor} = claim!()
        Process.send_after(self(), :renew, @renew_ms)
        Logger.info("кластер: номер узла Snowflake #{node_id}")
        {{:db, node_id, owner()}, node_id, floor}
      else
        path = path(Application.fetch_env!(:kitsulan, :data_dir))
        node_id = Application.fetch_env!(:kitsulan, :node_id)
        {{:file, path}, node_id, read!(path)}
      end

    Snowflake.init!(node_id)
    Snowflake.put_floor(floor)
    {:ok, warn_if_behind(%{backend: backend, reserved: floor, warned_at: nil}, floor)}
  end

  @impl true
  def handle_call({:reserve, ts}, _from, %{reserved: reserved} = state) when ts <= reserved do
    # Генератор мог начаться заново (`Snowflake.init!/1`) — отметка ему снова.
    Snowflake.put_reserved(reserved)
    {:reply, :ok, state}
  end

  def handle_call({:reserve, ts}, _from, state) do
    reserved = max(ts, now_ts()) + @ahead_ms

    case store(state.backend, reserved + Snowflake.epoch_ms()) do
      :ok ->
        Snowflake.put_reserved(reserved)
        {:reply, :ok, warn_if_behind(%{state | reserved: reserved}, ts)}

      {:error, reason} = error ->
        Logger.error(
          "Snowflake: отметка «выдано до» не записана (#{where(state.backend)}): #{inspect(reason)}"
        )

        {:reply, error, state}
    end
  end

  # Аренда номера продлевается; не продлилась — повтор в следующий раз: без аренды отметку всё равно не
  # сдвинуть, и id сверх неё узел не выдаст. Номер ушёл другому узлу — генератор начинает заново.
  @impl true
  def handle_info(:renew, %{backend: {:db, node_id, owner}} = state) do
    Process.send_after(self(), :renew, @renew_ms)

    case renew(node_id, owner) do
      :ok ->
        {:noreply, state}

      :lost ->
        Logger.error("кластер: аренду номера узла #{node_id} забрал другой узел — номер заново")
        {:stop, :lease_lost, state}

      {:error, reason} ->
        Logger.warning("кластер: аренда номера узла #{node_id} не продлена — #{inspect(reason)}")
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp store({:file, path}, unix_ms), do: write(path, unix_ms)

  defp store({:db, node_id, owner}, unix_ms) do
    case Repo.query(
           "UPDATE cluster_nodes SET reserved_until = GREATEST(reserved_until, $3) " <>
             "WHERE node_id = $1 AND owner = $2",
           [node_id, owner, unix_ms]
         ) do
      {:ok, %{num_rows: 1}} -> :ok
      {:ok, _} -> {:error, :lease_lost}
      {:error, error} -> {:error, error}
    end
  rescue
    error -> {:error, error}
  end

  defp where({:file, path}), do: path
  defp where({:db, node_id, _owner}), do: "номер узла #{node_id} в базе"

  # --- Аренда номера узла (кластер) ---

  defp owner, do: Atom.to_string(node())

  # Свой прежний номер (то же имя узла) или первый свободный; `KITSULAN_NODE_ID` задан — только он.
  # Ответ — номер и отметка «выдано до» в мс от эпохи Snowflake.
  defp claim! do
    candidates =
      case Application.get_env(:kitsulan, :cluster, [])[:node_id] do
        nil -> own_ids() ++ Enum.to_list(0..(Snowflake.fallback_node() - 1))
        node_id -> [node_id]
      end

    Enum.find_value(candidates, fn node_id ->
      case Repo.query!(
             """
             INSERT INTO cluster_nodes (node_id, owner, expires_at, reserved_until)
             VALUES ($1, $2, now() + make_interval(secs => $3), 0)
             ON CONFLICT (node_id) DO UPDATE
               SET owner = EXCLUDED.owner, expires_at = EXCLUDED.expires_at
               WHERE cluster_nodes.expires_at < now() OR cluster_nodes.owner = EXCLUDED.owner
             RETURNING reserved_until
             """,
             [node_id, owner(), @lease_s]
           ) do
        %{rows: [[unix_ms]]} -> {node_id, max(unix_ms - Snowflake.epoch_ms(), 0)}
        %{rows: []} -> nil
      end
    end) || raise "кластер: нет свободного номера узла Snowflake (#{inspect(candidates)} заняты)"
  end

  defp own_ids do
    Repo.query!("SELECT node_id FROM cluster_nodes WHERE owner = $1", [owner()]).rows
    |> Enum.map(&hd/1)
  end

  defp renew(node_id, owner) do
    case Repo.query(
           "UPDATE cluster_nodes SET expires_at = now() + make_interval(secs => $3) " <>
             "WHERE node_id = $1 AND owner = $2",
           [node_id, owner, @lease_s]
         ) do
      {:ok, %{num_rows: 1}} -> :ok
      {:ok, _} -> :lost
      {:error, error} -> {:error, error}
    end
  rescue
    error -> {:error, error}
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
