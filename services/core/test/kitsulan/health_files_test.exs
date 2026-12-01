defmodule Kitsulan.Health.FilesTest do
  @moduledoc "Р299: проверка «Хранилище файлов» — итог по статистике узла и очереди снятия ссылок."
  use ExUnit.Case, async: true

  alias Kitsulan.Health.Files

  @now ~U[2026-12-01 12:00:00Z]
  @gib 1024 * 1024 * 1024

  defp node(used, budget, total \\ 100 * @gib, free \\ 50 * @gib) do
    {:ok,
     %{
       "space" => %{
         "used_bytes" => used,
         "budget_bytes" => budget,
         "disk_total_bytes" => total,
         "disk_free_bytes" => free,
         "garbage_bytes" => 0
       },
       "files" => %{"files" => 1},
       "version" => %{"commit" => "abc"}
     }}
  end

  test "без вложений — выключено; узел не отвечает — беда" do
    assert %{status: "off"} = Files.evaluate({:error, :off}, {0, nil}, @now)

    assert %{status: "failed", problem: "узел Kitsunebi не отвечает"} =
             Files.evaluate({:error, :unavailable}, {0, nil}, @now)
  end

  test "место: от 90 % бюджета или мало на диске узла — мало места" do
    assert %{status: "ok"} = Files.evaluate(node(80, 100), {0, nil}, @now)
    assert %{status: "low"} = Files.evaluate(node(90, 100), {0, nil}, @now)
    assert %{status: "low"} = Files.evaluate(node(1, 100, 100 * @gib, 5 * @gib), {0, nil}, @now)
  end

  test "порча на диске узла — беда" do
    {:ok, node} = node(1, 100)
    node = Map.put(node, "integrity", %{"damaged_files" => 3})

    assert %{status: "failed", problem: "на диске узла испорчены файлы: 3", damaged_files: 3} =
             Files.evaluate({:ok, node}, {0, nil}, @now)
  end

  test "снятие ссылок стоит больше часа — беда, и у старого узла тоже" do
    fresh = ~N[2026-12-01 11:30:00]
    stuck = ~N[2026-12-01 10:30:00]

    assert %{status: "ok", releases_pending: 3} = Files.evaluate(node(1, 100), {3, fresh}, @now)

    assert %{
             status: "failed",
             problem: "снятие ссылок на 3 файлов не доходит до узла больше часа"
           } =
             Files.evaluate(node(1, 100), {3, stuck}, @now)

    assert %{status: "unknown", outdated: true} =
             Files.evaluate({:error, :outdated}, {0, nil}, @now)

    assert %{status: "failed", outdated: true} =
             Files.evaluate({:error, :outdated}, {3, stuck}, @now)
  end
end
