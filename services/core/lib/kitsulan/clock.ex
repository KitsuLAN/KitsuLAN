defmodule Kitsulan.Clock do
  @moduledoc """
  Сверка часов сервера с источниками точного времени (Р296). Часы ядро не трогает — их держит
  система хоста (chrony, `deploy/README.md`, «Время»); здесь только измерение: от точных часов
  зависят время в id и сообщениях, токены голоса на 5 минут, паспорта файлов и сертификаты.

  Через 10 с после старта и затем раз в час ядро спрашивает время у источников (`:time_sources`,
  в релизе `KITSULAN_TIME_SOURCES`) по SNTP (`Kitsulan.Clock.Sntp`) и берёт медиану ответивших:
  один врущий источник из трёх её не сдвинет. Итог — в `/readyz` и `kitsulan-admin status`:

  * `ok` — расхождение не больше секунды;
  * `skewed` — больше: предупреждение в журнал при каждой сверке, то есть не чаще раза в час;
  * `unknown` — никто не ответил (сеть без интернета) или сверки ещё не было;
  * `off` — источников нет, сверка выключена.

  Готовности (`/readyz`) расхождение не мешает: сервер отвечает, а 503 заставил бы мониторинг
  считать его неработающим.
  """

  use GenServer

  require Logger

  alias Kitsulan.Clock.Sntp

  @first_check_ms 10_000
  @every_ms 3_600_000
  @query_timeout_ms 2_000
  # Больше — часы не синхронизируются: ещё ничего не сломалось, но уже пора смотреть.
  @skew_ms 1_000

  @type report :: %{
          status: String.t(),
          offset_ms: integer() | nil,
          checked_at: String.t() | nil,
          sources: [map()]
        }

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Итог последней сверки."
  @spec report() :: report()
  def report, do: GenServer.call(__MODULE__, :report)

  @doc """
  Сверить сейчас с `sources` (`host` или `host:port`): медиана расхождений ответивших и ответ
  каждого. Плюс — часы сервера отстают, минус — спешат.
  """
  @spec measure([String.t()], timeout()) :: report()
  def measure(sources, timeout \\ @query_timeout_ms)

  def measure([], _timeout), do: %{empty(nil) | status: "off"}

  def measure(sources, timeout) do
    answers =
      sources
      |> Task.async_stream(&{&1, Sntp.query(&1, timeout)},
        timeout: timeout + 1_000,
        on_timeout: :kill_task
      )
      |> Enum.zip(sources)
      |> Enum.map(fn
        {{:ok, {source, {:ok, %{offset_ms: offset}}}}, _} -> %{source: source, offset_ms: offset}
        {{:ok, {source, {:error, reason}}}, _} -> %{source: source, error: describe(reason)}
        {{:exit, _reason}, source} -> %{source: source, error: "timeout"}
      end)

    checked_at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    case for(%{offset_ms: offset} <- answers, do: offset) do
      [] ->
        %{empty(checked_at) | sources: answers}

      offsets ->
        offset = median(offsets)
        status = if abs(offset) > @skew_ms, do: "skewed", else: "ok"
        %{status: status, offset_ms: offset, checked_at: checked_at, sources: answers}
    end
  end

  defp empty(checked_at),
    do: %{status: "unknown", offset_ms: nil, checked_at: checked_at, sources: []}

  defp median(values) do
    sorted = Enum.sort(values)
    count = length(sorted)
    middle = div(count, 2)

    if rem(count, 2) == 1,
      do: Enum.at(sorted, middle),
      else: div(Enum.at(sorted, middle - 1) + Enum.at(sorted, middle), 2)
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: to_string(reason)

  # --- GenServer ---

  @impl true
  def init(nil) do
    if sources() == [] do
      {:ok, %{report: measure([]), task: nil}}
    else
      Process.send_after(self(), :check, @first_check_ms)
      {:ok, %{report: empty(nil), task: nil}}
    end
  end

  @impl true
  def handle_call(:report, _from, state), do: {:reply, state.report, state}

  @impl true
  def handle_info(:check, %{task: nil} = state) do
    sources = sources()
    task = Task.async(fn -> measure(sources) end)
    {:noreply, %{state | task: task}}
  end

  def handle_info(:check, state), do: {:noreply, state}

  def handle_info({ref, report}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    warn(report)
    Process.send_after(self(), :check, @every_ms)
    {:noreply, %{state | report: report, task: nil}}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{task: %Task{ref: ref}} = state) do
    Process.send_after(self(), :check, @every_ms)
    {:noreply, %{state | task: nil}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp warn(%{status: "skewed", offset_ms: offset}) do
    direction = if offset > 0, do: "отстают", else: "спешат"

    Logger.warning(
      "Часы сервера #{direction} от точного времени на #{Float.round(abs(offset) / 1000, 1)} с. " <>
        "Время в новых сообщениях, токены голоса и паспорта файлов зависят от часов: " <>
        "настройте синхронизацию времени на хосте (deploy/README.md, «Время»)."
    )
  end

  defp warn(_report), do: :ok

  defp sources, do: Application.get_env(:kitsulan, :time_sources, [])
end
