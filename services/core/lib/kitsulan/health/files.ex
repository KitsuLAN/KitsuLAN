defmodule Kitsulan.Health.Files do
  @moduledoc """
  Хранилище файлов (Р299) — проверка `Kitsulan.Health`, раз в 10 минут: статистика узла Kitsunebi
  (`Kitsulan.Files.Node`) и очередь снятия ссылок ядра (`file_releases`, `Kitsulan.Files.Releaser`).

  * `off` — вложений на инстансе нет;
  * `ok`;
  * `low` — занято от 90 % бюджета узла или на его диске мало места (как у `Kitsulan.Health.Disk`):
    узел начнёт отпускать копии больших файлов, а потом отказывать в загрузке;
  * `failed` — узел не отвечает, снятие ссылок не доходит до него больше часа или на его диске
    испорчены файлы (Р301: байты куска не сошлись с его BLAKE3) — `problem`;
  * `unknown` — до первой проверки или узел старый и статистики не знает (`outdated`).
  """

  @behaviour Kitsulan.Health.Check

  import Ecto.Query

  alias Kitsulan.Files.Node
  alias Kitsulan.Health.Disk
  alias Kitsulan.Repo

  @full_share 0.9
  @stuck_s 3_600

  @impl true
  def name, do: :files

  @impl true
  def initial, do: %{status: "unknown", checked_at: nil}

  @impl true
  def first_ms, do: 15_000

  @impl true
  def every_ms, do: 600_000

  @impl true
  def run do
    case Node.stats() do
      {:error, :off} = off -> evaluate(off, {0, nil}, DateTime.utc_now())
      stats -> evaluate(stats, releases(), DateTime.utc_now())
    end
  end

  @impl true
  def warning(%{status: "failed", problem: problem}) do
    "Хранилище файлов: #{problem}. Журнал службы: docker compose -f deploy/compose.yaml logs " <>
      "kitsunebi."
  end

  def warning(%{status: "low"} = report) do
    "Хранилище файлов: занято #{gib(report.used_bytes)} ГиБ из бюджета " <>
      "#{gib(report.budget_bytes)} ГиБ, на диске узла свободно #{gib(report.disk_free_bytes)} ГиБ. " <>
      "Узел отпускает копии больших файлов, потом откажет в загрузке: увеличьте бюджет или диск."
  end

  def warning(_report), do: nil

  @doc false
  # Очередь снятия ссылок: сколько ждёт и когда встала самая старая.
  def releases do
    Repo.one(from r in "file_releases", select: {count(r.id), min(r.inserted_at)})
  end

  @doc false
  @spec evaluate({:ok, map()} | {:error, atom()}, {integer(), term()}, DateTime.t()) :: map()
  def evaluate(stats, {pending, oldest}, now) do
    oldest = oldest && DateTime.from_naive!(oldest, "Etc/UTC")

    report = %{
      releases_pending: pending,
      releases_oldest_at: oldest && DateTime.to_iso8601(DateTime.truncate(oldest, :second)),
      checked_at: now |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    }

    stuck? = oldest != nil and DateTime.diff(now, oldest) > @stuck_s

    case stats do
      {:error, :off} ->
        Map.put(report, :status, "off")

      {:error, :unavailable} ->
        Map.merge(report, %{status: "failed", problem: "узел Kitsunebi не отвечает"})

      {:error, :outdated} ->
        report
        |> Map.merge(%{status: "unknown", outdated: true})
        |> stuck(stuck?, pending)

      {:ok, %{"space" => space} = node} ->
        report
        |> Map.merge(%{
          used_bytes: space["used_bytes"],
          budget_bytes: space["budget_bytes"],
          disk_total_bytes: space["disk_total_bytes"],
          disk_free_bytes: space["disk_free_bytes"],
          garbage_bytes: space["garbage_bytes"],
          files: node["files"]["files"],
          damaged_files: damaged(node),
          node_commit: node["version"]["commit"],
          node_version: node["version"]["version"],
          node_build: node["version"]["build_number"],
          core_version: node["version"]["core_version"],
          status: if(full?(space), do: "low", else: "ok")
        })
        |> stuck(stuck?, pending)
        |> spoiled()
    end
  end

  # Порча на диске узла — беда, даже если место и очередь в порядке.
  defp spoiled(%{damaged_files: n} = report) when n > 0,
    do: Map.merge(report, %{status: "failed", problem: "на диске узла испорчены файлы: #{n}"})

  defp spoiled(report), do: report

  defp damaged(node), do: get_in(node, ["integrity", "damaged_files"]) || 0

  defp stuck(report, false, _pending), do: report

  defp stuck(report, true, pending) do
    Map.merge(report, %{
      status: "failed",
      problem: "снятие ссылок на #{pending} файлов не доходит до узла больше часа"
    })
  end

  defp full?(space) do
    budget = space["budget_bytes"]
    {total, free} = {space["disk_total_bytes"], space["disk_free_bytes"]}

    (is_integer(budget) and budget > 0 and space["used_bytes"] >= @full_share * budget) or
      (is_integer(total) and is_integer(free) and Disk.status(total, free) == "low")
  end

  defp gib(nil), do: "?"
  defp gib(bytes), do: Float.round(bytes / (1024 * 1024 * 1024), 1)
end
