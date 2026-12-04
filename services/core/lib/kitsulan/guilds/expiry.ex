defmodule Kitsulan.Guilds.Expiry do
  @moduledoc """
  Истечение сроков модерации (паритет 2.2): раз в минуту у лидера кластера — истёкшие тайм-ауты. Права их и
  так не считают (сравнение с часами, `Kitsulan.Guilds.Timeouts`); проход убирает строки и сообщает
  сообществу: участник без тайм-аута — `member_updated`, интерфейс снимает отметку без своих часов. Решает
  процесс сообщества (`Kitsulan.Guilds.Commands.expire_timeout/2`) — по свежим данным, так что тайм-аут,
  поставленный заново, остаётся. До 500 за проход.
  """

  use GenServer

  require Logger

  alias Kitsulan.Guilds.{Commands, Server, Timeouts}

  @interval_ms 60_000
  @batch 500

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Один проход: сколько сроков истекло."
  @spec sweep() :: non_neg_integer()
  def sweep do
    Enum.count(Timeouts.expired(@batch), fn {guild_id, user_id} ->
      safely(guild_id, {Commands, :expire_timeout, [user_id]}, "тайм-аут #{user_id}")
    end)
  end

  defp safely(guild_id, command, what) do
    match?({:ok, :expired}, Server.run(guild_id, command))
  rescue
    exception ->
      Logger.warning(
        "истечение (#{what}) в сообществе #{guild_id}: #{Exception.message(exception)}"
      )

      false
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
    case Application.get_env(:kitsulan, :expiry_interval_ms, @interval_ms) do
      nil -> :ok
      ms -> Process.send_after(self(), :tick, ms)
    end
  end
end
