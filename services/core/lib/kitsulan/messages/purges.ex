defmodule Kitsulan.Messages.Purges do
  @moduledoc """
  Лидер обрабатывает две независимые очереди. Снимки своих сообщений — в `Kitsulan.Messages.Bulk` (Р385).

  Удаление сообщений при бане (паритет 2.2, Р362), как у Fluxer: сообщения забаненного за последние секунды
  (до 7 дней) во всех каналах и ветках сообщества, в том числе архивных. Бан кладёт задачу в очередь
  `message_purges` в своей транзакции; этот процесс у лидера кластера проходит её сразу после бана (`kick/0`)
  и раз в полминуты. Удаляет процесс сообщества пачками (`Kitsulan.Messages.Commands.purge_author/4`) — с
  событиями `messages_deleted`, освобождением файлов и пометкой копий опубликованного. Задача уходит из
  очереди, когда удалять больше нечего; сбой или перезапуск — следующий проход продолжит.
  """

  use GenServer

  import Ecto.Query

  require Logger

  alias Kitsulan.{Messages, Repo, Snowflake}

  @interval_ms 30_000
  @batch 20

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Задача: сообщения `author_id` в сообществе за последние `seconds` (в транзакции бана); `actor` — кто забанил,
  для журнала действий (Р363).
  """
  def enqueue!(guild_id, author_id, seconds, actor) do
    since = DateTime.add(DateTime.utc_now(), -seconds, :second)

    Repo.insert_all("message_purges", [
      %{guild_id: guild_id, author_id: author_id, since: since, actor_id: actor}
    ])
  end

  # Граница — время записи (`inserted_at`, часы базы). Id сообщений могут опережать часы (Р313), но не
  # отставать от них: всё записанное с `since` лежит не ниже id этого момента — по нему ищет индекс.
  defp since_id(since) do
    ms = max(DateTime.to_unix(since, :millisecond), Snowflake.epoch_ms())
    Snowflake.compose(ms, 0, 0)
  end

  @doc "Пройти обе очереди. Возвращает число сообщений, удалённых при бане."
  @spec drain() :: non_neg_integer()
  def drain do
    Kitsulan.Messages.Bulk.drain()

    Repo.all(
      from p in "message_purges",
        order_by: p.id,
        limit: @batch,
        select: %{
          id: p.id,
          guild_id: p.guild_id,
          author_id: p.author_id,
          since: p.since,
          actor_id: p.actor_id
        }
    )
    |> Enum.map(&Map.put(&1, :since_id, since_id(&1.since)))
    |> Enum.reduce(0, fn job, total ->
      case safely(job) do
        {:ok, count} ->
          Repo.delete_all(from p in "message_purges", where: p.id == ^job.id)
          total + count

        :error ->
          total
      end
    end)
  end

  defp safely(job) do
    {:ok,
     job
     |> channels()
     |> Enum.reduce(0, fn channel_id, total -> total + purge(job, channel_id) end)}
  rescue
    exception ->
      Logger.warning(
        "удаление сообщений #{job.author_id} при бане: #{Exception.message(exception)}"
      )

      :error
  end

  # Каналы и ветки сообщества, где у автора есть сообщения не старше рубежа.
  defp channels(job) do
    channels =
      from c in "guild_channels",
        where: c.guild_id == ^job.guild_id and is_nil(c.deleted_at),
        select: c.id

    threads =
      from t in "threads",
        where: t.guild_id == ^job.guild_id and is_nil(t.deleted_at),
        select: t.id

    ids = Repo.all(union_all(channels, ^threads))

    Repo.all(
      from m in "messages",
        where: m.channel_id in ^ids and m.id >= ^job.since_id and m.author_id == ^job.author_id,
        where: m.inserted_at >= ^job.since,
        distinct: true,
        select: m.channel_id
    )
  end

  defp purge(job, channel_id) do
    since = {job.since_id, job.since}

    case Messages.purge_author(job.guild_id, channel_id, job.author_id, since, job.actor_id) do
      {:ok, 0} ->
        0

      {:ok, count} ->
        if count < Kitsulan.Messages.Store.max_delete(),
          do: count,
          else: count + purge(job, channel_id)

      {:error, error} ->
        raise "канал #{channel_id}: #{inspect(error)}"
    end
  end

  @doc "Новая задача удаления: пройти очереди сейчас — у лидера кластера."
  @spec kick() :: :ok
  def kick do
    if interval() != nil do
      for node <- [node() | Node.list()], do: send({__MODULE__, node}, :drain)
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
    if Kitsulan.Cluster.leader?(), do: drain()
    {:noreply, state}
  end

  def handle_info(:tick, state) do
    if Kitsulan.Cluster.leader?(), do: drain()
    schedule()
    {:noreply, state}
  end

  # В тестах — без расписания и без `kick/0`: очередь проходят сами тесты (`drain/0`).
  defp interval, do: Application.get_env(:kitsulan, :message_purge_interval_ms, @interval_ms)

  defp schedule do
    case interval() do
      nil -> :ok
      ms -> Process.send_after(self(), :tick, ms)
    end
  end
end
