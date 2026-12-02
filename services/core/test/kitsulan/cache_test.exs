defmodule Kitsulan.CacheTest do
  @moduledoc "Р311: кеш в памяти — попадания, отсутствие, сброс, одна загрузка на ключ."
  use ExUnit.Case, async: false

  alias Kitsulan.Cache

  setup do
    previous = Application.get_env(:kitsulan, Kitsulan.Cache, [])
    Application.put_env(:kitsulan, Kitsulan.Cache, enabled: true)
    Cache.clear()

    on_exit(fn ->
      Application.put_env(:kitsulan, Kitsulan.Cache, previous)
      Cache.clear()
    end)

    {:ok, calls} = Agent.start_link(fn -> 0 end)
    %{calls: calls, key: {:test, make_ref()}}
  end

  defp loader(calls, result, sleep_ms \\ 0) do
    fn ->
      Agent.update(calls, &(&1 + 1))
      Process.sleep(sleep_ms)
      result
    end
  end

  defp calls(agent), do: Agent.get(agent, & &1)

  test "a value and an absence are remembered: the loader runs once", %{calls: calls, key: key} do
    assert Cache.fetch(key, loader(calls, {:ok, 42})) == {:ok, 42}
    assert Cache.fetch(key, loader(calls, {:ok, 0})) == {:ok, 42}
    assert calls(calls) == 1

    missing = {:test, make_ref()}
    assert Cache.fetch(missing, loader(calls, :none)) == :none
    assert Cache.fetch(missing, loader(calls, {:ok, 1})) == :none
    assert calls(calls) == 2
  end

  test "an absence is forgotten after its own time to live", %{calls: calls, key: key} do
    assert Cache.fetch(key, loader(calls, :none), none_ttl: 40) == :none
    Process.sleep(80)
    assert Cache.fetch(key, loader(calls, {:ok, :found}), none_ttl: 40) == {:ok, :found}
  end

  test "invalidate drops a key; invalidate_dep drops everything that depends on it",
       %{calls: calls, key: key} do
    assert Cache.fetch(key, loader(calls, {:ok, 1})) == {:ok, 1}
    Cache.invalidate(key)
    assert Cache.fetch(key, loader(calls, {:ok, 2})) == {:ok, 2}

    # Две сессии одного пользователя: сброс пользователя — промах у обеих.
    a = {:test, make_ref()}
    b = {:test, make_ref()}
    deps = [deps: fn _ -> [{:user, 7}] end]
    assert Cache.fetch(a, loader(calls, {:ok, :a}), deps) == {:ok, :a}
    assert Cache.fetch(b, loader(calls, {:ok, :b}), deps) == {:ok, :b}
    Cache.invalidate_dep({:user, 7})
    assert Cache.fetch(a, loader(calls, {:ok, :a2}), deps) == {:ok, :a2}
    assert Cache.fetch(b, loader(calls, {:ok, :b2}), deps) == {:ok, :b2}
    assert calls(calls) == 6
  end

  test "concurrent misses load the key once", %{calls: calls, key: key} do
    results =
      1..20
      |> Enum.map(fn _ ->
        Task.async(fn -> Cache.fetch(key, loader(calls, {:ok, :once}, 50)) end)
      end)
      |> Enum.map(&Task.await/1)

    assert Enum.uniq(results) == [{:ok, :once}]
    assert calls(calls) == 1
  end

  test "an invalidation during a load keeps the loaded value out", %{calls: calls, key: key} do
    stale = fn ->
      Agent.update(calls, &(&1 + 1))
      # Запись в базе изменилась, пока шла загрузка.
      Cache.invalidate(key)
      {:ok, :stale}
    end

    assert Cache.fetch(key, stale) == {:ok, :stale}
    assert Cache.fetch(key, loader(calls, {:ok, :fresh})) == {:ok, :fresh}
  end

  test "a crashed loader does not block those waiting for it", %{calls: calls, key: key} do
    leader =
      Task.async(fn ->
        try do
          Cache.fetch(key, fn ->
            Process.sleep(30)
            raise "база недоступна"
          end)
        rescue
          RuntimeError -> :crashed
        end
      end)

    Process.sleep(5)
    assert Cache.fetch(key, loader(calls, {:ok, :recovered})) == {:ok, :recovered}
    assert Task.await(leader) == :crashed
  end

  test "many keys: hits from the cache, misses in one load, absences remembered", %{calls: calls} do
    [a, b, c] = for _ <- 1..3, do: {:test, make_ref()}

    load = fn keys ->
      Agent.update(calls, &(&1 + 1))
      Map.new(keys -- [c], &{&1, :loaded})
    end

    deps = [deps: fn _ -> [{:user, 9}] end]
    assert Cache.fetch_many([a, c], load, deps) == %{a => :loaded}
    assert Cache.fetch_many([a, b, c], load, deps) == %{a => :loaded, b => :loaded}
    # `c` — отсутствие запомнено; `b` догружен один.
    assert calls(calls) == 2

    Cache.invalidate_dep({:user, 9})
    assert Cache.fetch_many([a, b], load, deps) == %{a => :loaded, b => :loaded}
    assert calls(calls) == 3
  end

  test "a disabled cache calls the loader every time", %{calls: calls, key: key} do
    Application.put_env(:kitsulan, Kitsulan.Cache, enabled: false)
    Cache.fetch(key, loader(calls, {:ok, 1}))
    Cache.fetch(key, loader(calls, {:ok, 1}))
    assert calls(calls) == 2
  end
end
