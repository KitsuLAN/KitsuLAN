defmodule Kitsulan.Cache do
  @moduledoc """
  Кеш в памяти узла (Р311, `docs/REVIEW_db_postgres.md` § 4) — то, что ядро читало из базы на каждом
  вызове: сессии, маршруты каналов, настройки инстанса, политика размещения.

  Хранилище — Nebulex (`Kitsulan.Cache.Store`, ETS с поколениями). Поверх него — приёмы прототипа
  владельца, которых в Nebulex нет:

  - **Один поход в базу за ключом.** При промахе грузит один процесс, остальные ждут, пока значение
    появится (до 5 с; дальше грузят сами).
  - **Срок с разбросом ±10 %** — записи не протухают разом.
  - **Отсутствие тоже запоминается** (`:none`, по умолчанию на 30 с): перебор чужих токенов и каналов
    не гоняет базу.
  - **Сброс** — `invalidate/1` (ключ) и `invalidate_dep/1` (зависимость, например пользователь — у всех
    его сессий): сразу на своём узле и рассылкой Phoenix.PubSub на остальные. Загрузка, начатая до
    сброса, своё значение не кладёт: её отменяет счётчик сбросов (эпоха).

  Сбрасывать — после того, как запись в базе зафиксирована: иначе соседний процесс успеет загрузить
  старое значение и положить его без срока.

  В тестах кеш выключен (`config :kitsulan, Kitsulan.Cache, enabled: false`): у параллельных тестов —
  свои песочницы базы, а кеш — один на узел. Его проверяют последовательные тесты, включая на время.
  """

  alias Kitsulan.Cache.{Keeper, Store}

  @type key :: term()
  @type dep :: term()
  @type loader :: (-> {:ok, term()} | :none)

  @none_ttl 30_000
  @wait_limit_ms 5_000

  @doc """
  Значение по ключу: из кеша или из `loader` — `{:ok, value}` (запомнить на `:ttl`) или `:none`
  (запомнить отсутствие на `:none_ttl`). `:deps` — функция значения, отдающая зависимости: их сброс
  делает запись промахом.
  """
  @spec fetch(key(), loader(), keyword()) :: {:ok, term()} | :none
  def fetch(key, loader, opts \\ []) do
    if enabled?() do
      case lookup(key) do
        {:hit, result} ->
          event(:hit, key)
          result

        :miss ->
          event(:miss, key)
          load(key, loader, opts)
      end
    else
      loader.()
    end
  end

  @doc """
  Значения по многим ключам разом (карточки людей пачки, Р311 шаг 4): найденные в кеше — из него,
  остальные — одним вызовом `loader` со списком промахов; он отдаёт `%{ключ => значение}`, не
  найденное запоминается как отсутствие. Ответ — `%{ключ => значение}` без отсутствующих. Опции — как у
  `fetch/3`. Одной загрузки на ключ здесь нет: одновременные промахи грузят каждый свою пачку.
  """
  @spec fetch_many([key()], ([key()] -> %{key() => term()}), keyword()) :: %{key() => term()}
  def fetch_many(keys, loader, opts \\ []) do
    if enabled?() do
      {hits, misses} =
        Enum.reduce(keys, {%{}, []}, fn key, {hits, misses} ->
          found = lookup(key)
          event(if(found == :miss, do: :miss, else: :hit), key)

          case found do
            {:hit, {:ok, value}} -> {Map.put(hits, key, value), misses}
            {:hit, :none} -> {hits, misses}
            :miss -> {hits, [key | misses]}
          end
        end)

      load_many(Enum.reverse(misses), hits, loader, opts)
    else
      loader.(keys)
    end
  end

  @doc "Сбросить ключ на всех узлах."
  @spec invalidate(key()) :: :ok
  def invalidate(key), do: broadcast({:key, key})

  @doc "Сбросить всё, что зависит от `dep`, на всех узлах."
  @spec invalidate_dep(dep()) :: :ok
  def invalidate_dep(dep), do: broadcast({:dep, dep})

  @doc "Очистить кеш на всех узлах."
  @spec clear() :: :ok
  def clear, do: broadcast(:all)

  @doc false
  # Сброс у себя — и по вызову, и по рассылке с другого узла (`Kitsulan.Cache.Keeper`).
  def apply_locally(:all) do
    Keeper.bump_epoch()
    if started?(), do: Store.delete_all!()
    :ok
  end

  def apply_locally({:key, key}) do
    Keeper.bump_epoch()
    if started?(), do: Store.delete!(key)
    :ok
  end

  def apply_locally({:dep, dep}) do
    Keeper.bump_epoch()
    Keeper.bump(dep)
    :ok
  end

  defp broadcast(what) do
    apply_locally(what)
    Keeper.broadcast(what)
  end

  defp enabled?, do: Application.get_env(:kitsulan, __MODULE__, [])[:enabled] != false

  defp started?, do: Process.whereis(Store) != nil

  # --- Чтение ---

  defp lookup(key) do
    case Store.get!(key) do
      nil ->
        :miss

      :none ->
        {:hit, :none}

      {:value, value, deps} ->
        if Enum.all?(deps, fn {dep, generation} -> Keeper.generation(dep) == generation end),
          do: {:hit, {:ok, value}},
          else: :miss
    end
  end

  # --- Загрузка: один процесс на ключ ---

  defp load(key, loader, opts) do
    case Keeper.claim(key) do
      :leader -> lead(key, loader, opts)
      {:wait, pid} -> wait(key, pid, loader, opts, 0, 1)
    end
  end

  defp lead(key, loader, opts) do
    epoch = Keeper.epoch()
    started = System.monotonic_time()

    try do
      result = loader.()
      event(:load, key, System.monotonic_time() - started)
      store(key, result, epoch, opts)
      result
    after
      Keeper.release(key)
    end
  end

  # Ждём значение, пока грузит другой; он кончил, не положив (сброс во время загрузки) или упал, —
  # пробуем сами.
  defp wait(key, pid, loader, opts, waited, step) do
    case lookup(key) do
      {:hit, result} ->
        result

      :miss ->
        cond do
          not Keeper.flying?(key, pid) ->
            load(key, loader, opts)

          waited >= @wait_limit_ms ->
            loader.()

          true ->
            Process.sleep(step)
            wait(key, pid, loader, opts, waited + step, min(step * 2, 50))
        end
    end
  end

  defp load_many([], hits, _loader, _opts), do: hits

  defp load_many(misses, hits, loader, opts) do
    epoch = Keeper.epoch()
    started = System.monotonic_time()
    loaded = loader.(misses)
    event(:load, hd(misses), System.monotonic_time() - started)

    for key <- misses do
      result = if Map.has_key?(loaded, key), do: {:ok, Map.fetch!(loaded, key)}, else: :none
      store(key, result, epoch, opts)
    end

    Map.merge(hits, loaded)
  end

  # Положить, только если со старта загрузки ничего не сбрасывали.
  defp store(key, result, epoch, opts) do
    if Keeper.epoch() == epoch do
      case result do
        {:ok, value} ->
          deps = for dep <- deps(opts, value), do: {dep, Keeper.generation(dep)}
          Store.put!(key, {:value, value, deps}, ttl: jitter(Keyword.get(opts, :ttl, :infinity)))

        :none ->
          Store.put!(key, :none, ttl: jitter(Keyword.get(opts, :none_ttl, @none_ttl)))
      end
    end

    :ok
  end

  defp deps(opts, value) do
    case Keyword.get(opts, :deps) do
      nil -> []
      fun -> fun.(value)
    end
  end

  defp jitter(:infinity), do: :infinity
  defp jitter(ttl), do: max(1, round(ttl * (0.9 + :rand.uniform() * 0.2)))

  defp event(name, key, duration \\ nil) do
    measurements = if duration, do: %{count: 1, duration: duration}, else: %{count: 1}
    :telemetry.execute([:kitsulan, :cache, name], measurements, %{kind: kind(key)})
  end

  defp kind(key) when is_tuple(key), do: elem(key, 0)
  defp kind(key), do: key
end
