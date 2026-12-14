defmodule Kitsulan.Guilds.Expiry do
  @moduledoc """
  Истечение сроков модерации (паритет 2.2): раз в минуту у лидера кластера — истёкшие тайм-ауты и баны на
  срок. Проверки их и так не считают (сравнение с часами: `Kitsulan.Guilds.Timeouts`,
  `Kitsulan.Guilds.State.banned?/2`); проход убирает строки и сообщает сообществу: участник без тайм-аута —
  `member_updated` (интерфейс снимает отметку без своих часов), снятый бан — `ban_removed` (список банов у
  модераторов). Решает процесс сообщества (`Kitsulan.Guilds.Commands.expire_timeout/2`, `expire_ban/2`) —
  по свежим данным, так что поставленное заново остаётся. До 500 каждого вида за проход.

  Здесь же — запасной путь временного членства: обычно участника удаляет процесс сообщества, когда
  присутствие говорит «не в сети»; но процесс мог спать, а узел — упасть. Временные участники без
  подключённой сессии, вступившие больше двух минут назад (успеть подключиться после регистрации по
  инвайту), удаляются (`Commands.remove_temporary/2`).
  """

  use GenServer

  require Logger

  import Ecto.Query

  alias Kitsulan.Guilds.{Ban, Commands, Member, Server, Timeouts}
  alias Kitsulan.Repo

  @interval_ms 60_000
  @batch 500
  @temporary_grace_s 120

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Один проход: сколько сроков истекло."
  @spec sweep() :: non_neg_integer()
  def sweep do
    timeouts =
      Enum.count(Timeouts.expired(@batch), fn {guild_id, user_id} ->
        safely(guild_id, {Commands, :expire_timeout, [user_id]}, "тайм-аут #{user_id}")
      end)

    bans =
      Repo.all(
        from b in Ban,
          where: not is_nil(b.expires_at) and b.expires_at <= ^DateTime.utc_now(),
          order_by: b.expires_at,
          limit: @batch,
          select: {b.guild_id, b.user_id}
      )

    temporary =
      Repo.all(
        from m in Member,
          where: m.temporary,
          where: m.joined_at < ^DateTime.add(DateTime.utc_now(), -@temporary_grace_s, :second),
          limit: @batch,
          select: {m.guild_id, m.user_id}
      )
      |> Enum.reject(fn {_guild_id, user_id} -> Kitsulan.Presence.connected?(user_id) end)

    Kitsulan.Guilds.Visit.sweep() + timeouts +
      Enum.count(bans, fn {guild_id, user_id} ->
        safely(guild_id, {Commands, :expire_ban, [user_id]}, "бан #{user_id}")
      end) +
      Enum.count(temporary, fn {guild_id, user_id} ->
        safely(guild_id, {Commands, :remove_temporary, [user_id]}, "временный #{user_id}")
      end)
  end

  defp safely(guild_id, command, what) do
    match?({:ok, outcome} when outcome in [:expired, :removed], Server.run(guild_id, command))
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
