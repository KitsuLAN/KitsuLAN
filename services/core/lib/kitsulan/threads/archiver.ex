defmodule Kitsulan.Threads.Archiver do
  @moduledoc """
  Автоархив веток (Р360), как у Fluxer: раз в минуту у лидера кластера — активные ветки, где от последнего
  сообщения (или последнего ухода в архив) прошёл их срок, уходят в архив. Кандидатов отбирает база, до
  200 за проход; решает процесс сообщества (`Kitsulan.Threads.Commands.auto_archive/2`) — по свежим
  данным, так что ветка, где только что написали, остаётся.
  """

  use GenServer

  import Ecto.Query

  require Logger

  alias Kitsulan.Guilds.Server
  alias Kitsulan.Repo
  alias Kitsulan.Threads.{Commands, Thread}

  @interval_ms 60_000
  @batch 200

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Один проход: сколько веток ушло в архив."
  @spec sweep() :: non_neg_integer()
  def sweep do
    epoch = Kitsulan.Snowflake.epoch_ms()

    candidates =
      Repo.all(
        from t in Thread,
          left_join: s in Kitsulan.Messages.ChannelState,
          on: s.channel_id == t.id,
          where: not t.archived and is_nil(t.deleted_at),
          where:
            fragment(
              "greatest(?, to_timestamp(((coalesce(?, 0) >> 22) + ?) / 1000.0)) + make_interval(mins => ?) <= now()",
              t.archived_at,
              s.last_message_id,
              ^epoch,
              t.auto_archive_minutes
            ),
          order_by: t.archived_at,
          limit: @batch,
          select: {t.guild_id, t.id}
      )

    Enum.count(candidates, fn {guild_id, thread_id} ->
      match?({:ok, :archived}, safely(guild_id, thread_id))
    end)
  end

  defp safely(guild_id, thread_id) do
    Server.run(guild_id, {Commands, :auto_archive, [thread_id]})
  rescue
    exception ->
      Logger.warning("автоархив ветки #{thread_id}: #{Exception.message(exception)}")
      :error
  end

  @impl true
  def init(_opts) do
    schedule()
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, state) do
    if Kitsulan.Cluster.leader?(), do: sweep()
    schedule()
    {:noreply, state}
  end

  # В тестах — без расписания: проход зовут сами тесты (`sweep/0`).
  defp schedule do
    case Application.get_env(:kitsulan, :thread_archive_interval_ms, @interval_ms) do
      nil -> :ok
      ms -> Process.send_after(self(), :tick, ms)
    end
  end
end
