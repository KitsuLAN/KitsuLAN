defmodule Kitsulan.Health.Runner do
  @moduledoc """
  Процесс одной проверки (`Kitsulan.Health.Check`): проверяет в свой срок и кладёт отчёт в общую
  таблицу `Kitsulan.Health`. Проверка упала — отчёт `unknown` с текстом ошибки, а не падение
  процесса. Предупреждение уходит в журнал, когда появилось или сменился статус, и повторяется не
  чаще раза в час: проверка раз в 10 минут журнал не засоряет.
  """

  use GenServer

  require Logger

  alias Kitsulan.Health

  @repeat_warning_ms 3_600_000

  def child_spec(check),
    do: %{id: check, start: {__MODULE__, :start_link, [check]}}

  def start_link(check), do: GenServer.start_link(__MODULE__, check, name: via(check.name()))

  @doc "Проверить сейчас и вернуть отчёт."
  @spec check_now(atom()) :: map()
  def check_now(name), do: GenServer.call(via(name), :check_now, 30_000)

  defp via(name), do: Module.concat(__MODULE__, name |> Atom.to_string() |> Macro.camelize())

  # --- GenServer ---

  @impl true
  def init(check) do
    Health.put(check.name(), check.initial())
    if ms = check.first_ms(), do: Process.send_after(self(), :check, ms)
    {:ok, %{check: check, warned_status: nil, warned_at: nil}}
  end

  @impl true
  def handle_call(:check_now, _from, state) do
    {report, state} = check(state)
    {:reply, report, state}
  end

  @impl true
  def handle_info(:check, state) do
    {_report, state} = check(state)
    Process.send_after(self(), :check, state.check.every_ms())
    {:noreply, state}
  end

  defp check(%{check: check} = state) do
    report =
      try do
        check.run()
      rescue
        error -> %{status: "unknown", error: Exception.message(error)}
      end

    problems = Health.problems()
    Health.put(check.name(), report)
    Phoenix.PubSub.broadcast(Kitsulan.PubSub, Health.topic(), {:health, check.name(), report})

    # Набор бед сменился — администраторам в клиенте (точка у «Сервер»).
    with changed when changed != problems <- Health.problems(),
         do:
           Phoenix.PubSub.broadcast(
             Kitsulan.PubSub,
             Health.problems_topic(),
             {:instance_health, changed}
           )

    {report, warn(state, report, check.warning(report))}
  end

  defp warn(state, _report, nil), do: %{state | warned_status: nil}

  defp warn(state, %{status: status}, warning) do
    now = System.monotonic_time(:millisecond)

    if status != state.warned_status or now - state.warned_at >= @repeat_warning_ms do
      Logger.warning(warning)
      %{state | warned_status: status, warned_at: now}
    else
      state
    end
  end
end
