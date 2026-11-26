defmodule Kitsulan.Janitor do
  @moduledoc """
  Фоновая уборка раз в час:

  * журнал изменений каналов старше срока инстанса (Р38) — кто отсутствовал
    дольше, получит `ChannelTooLong`;
  * ключи идемпотентности старше 24 часов (transport.md § 1.2).
  """

  use GenServer

  import Ecto.Query

  require Logger

  alias Kitsulan.{Instance, Repo}
  alias Kitsulan.Messages.Change

  @interval_ms 60 * 60_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Уборка прямо сейчас; возвращает, сколько удалено."
  @spec sweep() :: %{changes: non_neg_integer(), idempotency_keys: non_neg_integer()}
  def sweep do
    days = Instance.settings().change_log_days
    changes_before = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)
    keys_before = NaiveDateTime.add(NaiveDateTime.utc_now(), -86_400, :second)

    {changes, _} = Repo.delete_all(from c in Change, where: c.inserted_at < ^changes_before)
    {keys, _} = Repo.delete_all(from k in "idempotency_keys", where: k.inserted_at < ^keys_before)
    %{changes: changes, idempotency_keys: keys}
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

      if removed.changes + removed.idempotency_keys > 0,
        do: Logger.info("уборка: #{inspect(removed)}")
    rescue
      exception -> Logger.error("уборка упала: " <> Exception.message(exception))
    end

    Process.send_after(self(), :sweep, interval)
    {:noreply, interval}
  end
end
