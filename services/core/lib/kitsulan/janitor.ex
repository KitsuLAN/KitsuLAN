defmodule Kitsulan.Janitor do
  @moduledoc """
  Фоновая уборка раз в час:

  * журнал изменений каналов старше срока инстанса (Р38) — кто отсутствовал
    дольше, получит `ChannelTooLong`;
  * ключи идемпотентности старше 24 часов (transport.md § 1.2);
  * мягко удалённые сообщества и каналы (`docs/REVIEW_db.md` § 7.3) —
    сообщения порциями, каждая своей короткой транзакцией, затем строки;
  * приглашения, истёкшие больше 30 дней назад, и устройства, отозванные
    больше 30 дней назад (§ 2.4).
  """

  use GenServer

  import Ecto.Query

  require Logger

  alias Kitsulan.{Instance, Repo}
  alias Kitsulan.Guilds.{Channel, Guild}
  alias Kitsulan.Identity.Device
  alias Kitsulan.Messages.{Change, Message}

  @interval_ms 60 * 60_000
  @purge_batch 5_000
  @stale_days 30

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Уборка прямо сейчас; возвращает, сколько удалено."
  @spec sweep() :: %{atom() => non_neg_integer()}
  def sweep do
    days = Instance.settings().change_log_days
    changes_before = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)
    keys_before = NaiveDateTime.add(NaiveDateTime.utc_now(), -86_400, :second)

    {changes, _} = Repo.delete_all(from c in Change, where: c.inserted_at < ^changes_before)
    {keys, _} = Repo.delete_all(from k in "idempotency_keys", where: k.inserted_at < ^keys_before)

    %{changes: changes, idempotency_keys: keys}
    |> Map.merge(purge_deleted())
    |> Map.merge(drop_stale())
  end

  @doc """
  Стирает мягко удалённое: сообщения удалённых каналов и всех каналов
  удалённых сообществ — порциями по #{@purge_batch}; затем строки каналов
  (каскад уносит состояние потока, журнал, прочитанное, настройки, права);
  затем сообщества (каскад — участники, роли, баны, инвайты).
  """
  @spec purge_deleted() :: %{atom() => non_neg_integer()}
  def purge_deleted do
    channel_ids =
      Repo.all(
        from c in Channel,
          left_join: g in Guild,
          on: g.id == c.guild_id,
          where: not is_nil(c.deleted_at) or not is_nil(g.deleted_at),
          select: c.id
      )

    messages = Enum.reduce(channel_ids, 0, &(purge_messages(&1) + &2))
    {channels, _} = Repo.delete_all(from c in Channel, where: c.id in ^channel_ids)
    {guilds, _} = Repo.delete_all(from g in Guild, where: not is_nil(g.deleted_at))

    %{deleted_messages: messages, deleted_channels: channels, deleted_guilds: guilds}
  end

  defp purge_messages(channel_id, removed \\ 0) do
    batch =
      from m in Message, where: m.channel_id == ^channel_id, select: m.id, limit: @purge_batch

    case Repo.delete_all(from m in Message, where: m.id in subquery(batch)) do
      {@purge_batch, _} -> purge_messages(channel_id, removed + @purge_batch)
      {count, _} -> removed + count
    end
  end

  defp drop_stale do
    before = DateTime.add(DateTime.utc_now(), -@stale_days * 86_400, :second)

    {guild_invites, _} =
      Repo.delete_all(from i in Kitsulan.Guilds.Invite, where: i.expires_at < ^before)

    {instance_invites, _} =
      Repo.delete_all(from i in Kitsulan.Instance.Invite, where: i.expires_at < ^before)

    {devices, _} = Repo.delete_all(from d in Device, where: d.revoked_at < ^before)

    %{guild_invites: guild_invites, instance_invites: instance_invites, revoked_devices: devices}
  end

  @impl true
  def init(opts) do
    interval = Keyword.get(opts, :interval_ms, @interval_ms)
    Process.send_after(self(), :sweep, interval)
    {:ok, interval}
  end

  @impl true
  def handle_info(:sweep, interval) do
    try do
      removed = sweep()

      if Enum.any?(removed, fn {_what, count} -> count > 0 end),
        do: Logger.info("уборка: #{inspect(removed)}")
    rescue
      exception -> Logger.error("уборка упала: " <> Exception.message(exception))
    end

    Process.send_after(self(), :sweep, interval)
    {:noreply, interval}
  end
end
