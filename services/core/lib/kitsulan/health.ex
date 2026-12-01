defmodule Kitsulan.Health do
  @moduledoc """
  Состояние сервера (Р296, Р297, Р299): периодические проверки того, что сломается не сразу, но
  обязательно, — часы, место на диске, бэкап, хранилище файлов. Каждая проверка — модуль с поведением
  `Kitsulan.Health.Check` и свой процесс (`Kitsulan.Health.Runner`) со своим интервалом; итог —
  в общей таблице, её читают `/readyz`, `kitsulan-admin status` и потом панель администратора.

  Проверки только измеряют и предупреждают в журнал; готовности сервера они не мешают.
  """

  use Supervisor

  @table __MODULE__
  @checks [
    Kitsulan.Health.Clock,
    Kitsulan.Health.Disk,
    Kitsulan.Health.Backup,
    Kitsulan.Health.Files
  ]

  def start_link(_opts), do: Supervisor.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Итоги всех проверок: имя → отчёт (в каждом есть `status`)."
  @spec report() :: %{atom() => map()}
  def report, do: Map.new(@checks, &{&1.name(), report(&1.name())})

  @doc "Итог одной проверки."
  @spec report(atom()) :: map()
  def report(name) do
    case :ets.lookup(@table, name) do
      [{^name, report}] -> report
      [] -> %{status: "unknown"}
    end
  end

  @doc """
  Тема PubSub итогов: `{:health, имя, отчёт}` после каждой проверки — для открытых страниц панели
  администратора (Р298).
  """
  @spec topic() :: String.t()
  def topic, do: "health"

  # Статусы, которые значат беду: администратору пора смотреть.
  @problem_statuses ~w(skewed low failed stale)

  @doc "Проверки с бедой — для администраторов в клиенте (Р298): `[:backup]`; пусто — всё в порядке."
  @spec problems() :: [atom()]
  def problems do
    for check <- @checks, report(check.name()).status in @problem_statuses, do: check.name()
  end

  @doc """
  Тема PubSub набора бед: `{:instance_health, проблемы}`, когда он меняется, — сессиям шлюза
  администраторов (`InstanceHealthUpdated`).
  """
  @spec problems_topic() :: String.t()
  def problems_topic, do: "health:problems"

  @doc "Проверить сейчас, не дожидаясь срока, и вернуть итог."
  @spec check_now(atom()) :: map()
  def check_now(name), do: Kitsulan.Health.Runner.check_now(name)

  @doc false
  # Для `Kitsulan.Health.Runner`: записать итог.
  def put(name, report), do: :ets.insert(@table, {name, report})

  @impl true
  def init(nil) do
    # Таблица живёт, пока жив надзиратель: перезапуск проверки итоги остальных не теряет.
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])

    children = for check <- @checks, do: {Kitsulan.Health.Runner, check}
    Supervisor.init(children, strategy: :one_for_one)
  end
end
