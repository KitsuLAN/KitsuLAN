defmodule Kitsulan.Files.Releaser do
  @moduledoc """
  Доносит снятие ссылок на вложения до Kitsunebi (Р205): строки `file_releases`
  пишутся в транзакции удаления сообщения, этот процесс раз в полминуты снимает
  ссылки порциями и удаляет строки, на которых Kitsunebi ответил. Недоступен —
  строки ждут следующего прохода: ни одно снятие не теряется при перезапуске ядра.

  Так же — очередь трекера сообщества `tracker_ops` (Р357): ссылки ядра на рои чужих торрентов
  сообщений (+1 и −1, `Kitsulan.Files.track/4`). Её — по порядку: −1 раньше своего +1 оставил бы рой
  открытым. Новая ссылка ждать прохода не должна — `kick/0` после записи будит процесс на всех узлах,
  работает лидер.
  """

  use GenServer

  import Ecto.Query

  alias Kitsulan.{Files, Repo}

  @interval_ms 30_000
  @batch 100

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Пройти очередь сейчас; возвращает, сколько снято."
  @spec drain() :: non_neg_integer()
  def drain do
    rows =
      Repo.all(
        from r in "file_releases",
          order_by: r.id,
          limit: @batch,
          select: %{id: r.id, namespace: r.namespace, blake3: r.blake3, pinned: r.pinned}
      )

    done = for row <- rows, Files.unref(row.namespace, row.blake3, row.pinned) == :ok, do: row.id
    if done != [], do: Repo.delete_all(from r in "file_releases", where: r.id in ^done)

    if length(rows) == @batch and length(done) == @batch,
      do: length(done) + drain(),
      else: length(done)
  end

  @doc """
  Пройти очередь трекера (Р357) по порядку; возвращает, сколько донесено. Не донеслась операция — эта
  и следующие того же торрента ждут прохода, остальные идут.
  """
  @spec drain_tracker() :: non_neg_integer()
  def drain_tracker do
    rows =
      Repo.all(
        from o in "tracker_ops",
          order_by: o.id,
          limit: @batch,
          select: %{
            id: o.id,
            namespace: o.namespace,
            info_hash: o.info_hash,
            swarm: o.swarm,
            delta: o.delta
          }
      )

    {done, _stuck} =
      Enum.reduce(rows, {[], MapSet.new()}, fn row, {done, stuck} ->
        key = {row.namespace, row.info_hash}

        cond do
          MapSet.member?(stuck, key) ->
            {done, stuck}

          Files.track(row.namespace, row.info_hash, row.swarm, row.delta) == :ok ->
            {[row.id | done], stuck}

          true ->
            {done, MapSet.put(stuck, key)}
        end
      end)

    if done != [], do: Repo.delete_all(from o in "tracker_ops", where: o.id in ^done)

    if length(rows) == @batch and length(done) == @batch,
      do: length(done) + drain_tracker(),
      else: length(done)
  end

  @doc "Новые ссылки трекера записаны (Р357): пройти его очередь сейчас — у лидера кластера."
  @spec kick() :: :ok
  def kick do
    if Application.get_env(:kitsulan, :files_release_interval_ms, @interval_ms) != nil do
      for node <- [node() | Node.list()], do: send({__MODULE__, node}, :kick)
    end

    :ok
  end

  @impl true
  def init(_opts) do
    schedule()
    {:ok, nil}
  end

  @impl true
  def handle_info(:drain, state) do
    # В кластере ядра (Р342) — у лидера: два узла сняли бы одну ссылку дважды.
    if Files.url() != nil and Kitsulan.Cluster.leader?() do
      Files.Swarm.drain()
      drain()
      drain_tracker()
    end

    schedule()
    {:noreply, state}
  end

  def handle_info(:kick, state) do
    if Files.url() != nil and Kitsulan.Cluster.leader?() do
      Files.Swarm.drain()
      drain_tracker()
    end

    {:noreply, state}
  end

  # В тестах — без расписания и без `kick/0`: очереди проходят сами тесты (`drain/0`, `drain_tracker/0`).
  defp schedule do
    case Application.get_env(:kitsulan, :files_release_interval_ms, @interval_ms) do
      nil -> :ok
      interval -> Process.send_after(self(), :drain, interval)
    end
  end
end
