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
end
