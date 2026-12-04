defmodule Kitsulan.ClusterTest do
  @moduledoc "Р342: владелец ключа в кластере ядра — поровну по весам, мало переездов, лидер."
  use ExUnit.Case, async: true

  alias Kitsulan.Cluster

  defp member(name, weight \\ 1), do: %{node: name, weight: weight, roles: [:gateway, :places]}

  defp shares(candidates, keys) do
    keys
    |> Enum.map(&Cluster.owner_among({:guild, &1}, candidates))
    |> Enum.frequencies()
  end

  test "один узел — он и владелец, без кластера — этот узел" do
    assert Cluster.owner_among({:guild, 1}, [member(:a@h)]) == :a@h
    assert Cluster.owner({:guild, 42}) == node()
    assert Cluster.leader?()
    assert Cluster.least_loaded() == node()
  end

  test "ключи делятся поровну между узлами равного веса" do
    candidates = for name <- ~w(a@h b@h c@h d@h)a, do: member(name)
    counts = shares(candidates, 1..20_000)
    assert map_size(counts) == 4
    for {_node, count} <- counts, do: assert(count in 4_500..5_500)
  end

  test "вес растягивает долю: узел с весом 8 берёт вчетверо больше узла с весом 2" do
    candidates = [member(:pi@h, 2), member(:server@h, 8)]
    counts = shares(candidates, 1..20_000)
    ratio = counts[:server@h] / counts[:pi@h]
    assert ratio > 3.4 and ratio < 4.7
  end

  test "новый узел забирает только свою долю, остальные ключи на месте" do
    before = for name <- ~w(a@h b@h c@h)a, do: member(name)
    after_ = before ++ [member(:d@h)]

    moved =
      Enum.count(1..10_000, fn key ->
        old = Cluster.owner_among({:guild, key}, before)
        new = Cluster.owner_among({:guild, key}, after_)
        assert new == old or new == :d@h
        new != old
      end)

    # Около четверти ключей — к новому узлу, остальные не двигаются.
    assert moved in 2_200..2_800
  end

  test "владелец одинаков при любом порядке узлов" do
    candidates = for name <- ~w(c@h a@h b@h)a, do: member(name)

    for key <- 1..200 do
      assert Cluster.owner_among({:direct, key}, candidates) ==
               Cluster.owner_among({:direct, key}, Enum.reverse(candidates))
    end
  end

  describe "тёплое вступление (Р355)" do
    alias Kitsulan.Cluster.Warmup

    test "ждёт связи с соседями из DNS — не дольше 30 с" do
      assert Warmup.decide([:"kitsulan@10.0.0.2"], [], 1_000, 0) == :connect
      assert Warmup.decide([:"kitsulan@10.0.0.2"], [], 30_000, 0) == :join
    end

    test "потом — отметок присутствия от связанных соседей, не дольше 10 с" do
      assert Warmup.decide([], [:"kitsulan@10.0.0.2"], 2_000, 500) == :sync
      assert Warmup.decide([], [:"kitsulan@10.0.0.2"], 2_000, 10_000) == :join

      # Связи с одним так и нет, а от связанного отметки ещё идут — ждать их.
      assert Warmup.decide([:"kitsulan@10.0.0.3"], [:"kitsulan@10.0.0.2"], 30_000, 0) == :sync
    end

    test "соседи на связи и отметки получены — вступает; без DNS — соседей нет" do
      assert Warmup.decide([], [], 0, 0) == :join
      assert Warmup.expected_peers(nil, :"kitsulan@10.0.0.1") == []
      assert Warmup.expected_peers("", :"kitsulan@10.0.0.1") == []
    end
  end
end
