defmodule Kitsulan.Health.Disk do
  @moduledoc """
  Место на диске (Р297) — проверка `Kitsulan.Health`. На полном диске встают Postgres, Kitsunebi
  и отметка «выдано до» генератора id (Р295): сервер перестаёт записывать новое.

  Раз в 10 минут ядро смотрит (`df`) диск своего каталога данных. Тома Docker — база, Kitsunebi,
  данные ядра — обычно лежат на одном диске; Kitsunebi на отдельном диске эта проверка не видит.

  * `ok`;
  * `low` — свободно меньше 10% или меньше 1 ГиБ: предупреждение в журнал;
  * `unknown` — `df` не ответил.
  """

  @behaviour Kitsulan.Health.Check

  @low_share 0.10
  @low_bytes 1024 * 1024 * 1024

  @impl true
  def name, do: :disk

  @impl true
  def initial, do: %{status: "unknown", path: data_dir(), checked_at: nil}

  @impl true
  def first_ms, do: 10_000

  @impl true
  def every_ms, do: 600_000

  @impl true
  def run, do: measure(data_dir())

  @impl true
  def warning(%{status: "low", free_bytes: free, total_bytes: total}) do
    "На диске сервера свободно #{gib(free)} ГиБ из #{gib(total)} (#{percent(free, total)}%). " <>
      "Когда место кончится, база и файлы перестанут записываться: освободите место или " <>
      "расширьте диск."
  end

  def warning(_report), do: nil

  @doc "Место на диске, где лежит `path`."
  @spec measure(Path.t()) :: map()
  def measure(path) do
    checked_at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    case System.cmd("df", ["-Pk", path], stderr_to_stdout: true) do
      {output, 0} ->
        case parse_df(output) do
          {:ok, total, free} ->
            %{
              status: status(total, free),
              path: path,
              total_bytes: total,
              free_bytes: free,
              checked_at: checked_at
            }

          :error ->
            %{status: "unknown", path: path, error: "df: не разобрать", checked_at: checked_at}
        end

      {output, _code} ->
        %{status: "unknown", path: path, error: String.trim(output), checked_at: checked_at}
    end
  end

  @doc false
  # Вывод `df -Pk`: строка заголовка и строка диска — блоки по 1 КиБ, занято, свободно.
  @spec parse_df(String.t()) :: {:ok, non_neg_integer(), non_neg_integer()} | :error
  def parse_df(output) do
    with [_header, line | _] <- String.split(output, "\n", trim: true),
         [_fs, total, _used, free | _] <- String.split(line),
         {total, ""} <- Integer.parse(total),
         {free, ""} <- Integer.parse(free) do
      {:ok, total * 1024, free * 1024}
    else
      _ -> :error
    end
  end

  @doc false
  def status(total, free) do
    if free < @low_bytes or (total > 0 and free / total < @low_share), do: "low", else: "ok"
  end

  defp gib(bytes), do: Float.round(bytes / @low_bytes, 1)
  defp percent(_free, 0), do: 0
  defp percent(free, total), do: round(free * 100 / total)

  defp data_dir, do: Application.fetch_env!(:kitsulan, :data_dir)
end
