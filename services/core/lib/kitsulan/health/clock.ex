defmodule Kitsulan.Health.Clock do
  @moduledoc """
  Сверка часов сервера с источниками точного времени (Р296) — проверка `Kitsulan.Health`. Часы
  ядро не трогает — их держит система хоста (chrony, `deploy/README.md`, «Время»); здесь только
  измерение: от точных часов зависят время в id и сообщениях, токены голоса на 5 минут, паспорта
  файлов и сертификаты.

  Через 10 с после старта и затем раз в час ядро спрашивает время у источников (`:time_sources`,
  в релизе `KITSULAN_TIME_SOURCES`) по SNTP (`Kitsulan.Health.Sntp`) и берёт медиану ответивших:
  один врущий источник из трёх её не сдвинет.

  * `ok` — расхождение не больше секунды;
  * `skewed` — больше: предупреждение в журнал;
  * `unknown` — никто не ответил (сеть без интернета) или сверки ещё не было;
  * `off` — источников нет, сверка выключена.
  """

  @behaviour Kitsulan.Health.Check

  alias Kitsulan.Health.Sntp

  @query_timeout_ms 2_000
  # Больше — часы не синхронизируются: ещё ничего не сломалось, но уже пора смотреть.
  @skew_ms 1_000

  @impl true
  def name, do: :clock

  @impl true
  def initial, do: if(sources() == [], do: measure([]), else: empty(nil))

  @impl true
  def first_ms, do: if(sources() == [], do: nil, else: 10_000)

  @impl true
  def every_ms, do: 3_600_000

  @impl true
  def run, do: measure(sources())

  @impl true
  def warning(%{status: "skewed", offset_ms: offset}) do
    direction = if offset > 0, do: "отстают", else: "спешат"

    "Часы сервера #{direction} от точного времени на #{Float.round(abs(offset) / 1000, 1)} с. " <>
      "Время в новых сообщениях, токены голоса и паспорта файлов зависят от часов: " <>
      "настройте синхронизацию времени на хосте (deploy/README.md, «Время»)."
  end

  def warning(_report), do: nil

  @doc """
  Сверить сейчас с `sources` (`host` или `host:port`): медиана расхождений ответивших и ответ
  каждого. Плюс — часы сервера отстают, минус — спешат.
  """
  @spec measure([String.t()], timeout()) :: map()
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

  defp sources, do: Application.get_env(:kitsulan, :time_sources, [])
end
