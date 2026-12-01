defmodule Kitsulan.Health do
  @moduledoc """
  Состояние сервера (Р296, Р297): периодические проверки того, что сломается не сразу, но
  обязательно, — часы, место на диске, бэкап. Каждая проверка — модуль с поведением
  `Kitsulan.Health.Check` и свой процесс (`Kitsulan.Health.Runner`) со своим интервалом; итог —
  в общей таблице, её читают `/readyz`, `kitsulan-admin status` и потом панель администратора.

  Проверки только измеряют и предупреждают в журнал; готовности сервера они не мешают.
  """

  use Supervisor

  @table __MODULE__
  @checks [Kitsulan.Health.Clock, Kitsulan.Health.Disk, Kitsulan.Health.Backup]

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
