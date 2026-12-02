defmodule Kitsulan.Cache.Keeper do
  @moduledoc """
  Служебное состояние кеша (`Kitsulan.Cache`): таблицы ETS загрузок в полёте и поколений зависимостей,
  эпоха сбросов и рассылка сбросов между узлами (Phoenix.PubSub, тема `cache`). Таблицы — публичные:
  читают и пишут их вызывающие процессы, сам процесс только владеет ими и принимает рассылку.
  """
  use GenServer

  @flights :kitsulan_cache_flights
  @generations :kitsulan_cache_generations
  @topic "cache"

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Загрузка ключа: этот процесс — первый (`:leader`) или ждёт `pid`."
  @spec claim(term()) :: :leader | {:wait, pid()}
  def claim(key) do
    if :ets.insert_new(@flights, {key, self()}) do
      :leader
    else
      case :ets.lookup(@flights, key) do
        [{^key, pid}] ->
          if Process.alive?(pid) do
            {:wait, pid}
          else
            :ets.delete_object(@flights, {key, pid})
            claim(key)
          end

        [] ->
          claim(key)
      end
    end
  end

  @spec release(term()) :: :ok
  def release(key) do
    :ets.delete_object(@flights, {key, self()})
    :ok
  end

  @spec flying?(term(), pid()) :: boolean()
  def flying?(key, pid), do: :ets.lookup(@flights, key) == [{key, pid}] and Process.alive?(pid)

  @spec generation(term()) :: non_neg_integer()
  def generation(dep), do: :ets.lookup_element(@generations, {:dep, dep}, 2, 0)

  @spec bump(term()) :: :ok
  def bump(dep) do
    :ets.update_counter(@generations, {:dep, dep}, 1, {{:dep, dep}, 0})
    :ok
  end

  @spec epoch() :: non_neg_integer()
  def epoch, do: :ets.lookup_element(@generations, :epoch, 2, 0)

  @spec bump_epoch() :: :ok
  def bump_epoch do
    :ets.update_counter(@generations, :epoch, 1, {:epoch, 0})
    :ok
  end

  @doc "Сброс — остальным узлам; свой узел уже сбросил вызывающий."
  @spec broadcast(term()) :: :ok
  def broadcast(what) do
    if Process.whereis(Kitsulan.PubSub),
      do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, @topic, {:cache_invalidate, node(), what})

    :ok
  end

  @impl true
  def init(nil) do
    :ets.new(@flights, [:set, :public, :named_table, read_concurrency: true])
    :ets.new(@generations, [:set, :public, :named_table, read_concurrency: true])
    :ok = Phoenix.PubSub.subscribe(Kitsulan.PubSub, @topic)
    {:ok, nil}
  end

  @impl true
  def handle_info({:cache_invalidate, from, what}, state) do
    if from != node(), do: Kitsulan.Cache.apply_locally(what)
    {:noreply, state}
  end
end
