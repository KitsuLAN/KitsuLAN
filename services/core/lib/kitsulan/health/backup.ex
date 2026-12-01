defmodule Kitsulan.Health.Backup do
  @moduledoc """
  Состояние бэкапа (Р297) — проверка `Kitsulan.Health`. Служба `backup` пишет его в каталог данных
  ядра (`backup-status/`, она монтирует этот том): по файлу на событие, строки `ключ=значение`.

  * `schedule` — расписание запущено: `at`, `interval_hours`;
  * `backup` — последняя попытка: `status` (`ok`, `failed`), `at`, `step` неудачи, `last_ok_at`;
  * `check` — проверка хранилища после бэкапа (`restic check`);
  * `read-check` — раз в неделю чтение части данных хранилища;
  * `restore-check` — раз в месяц пробное восстановление базы во временную: `users` — сколько
    пользователей в ней нашлось.

  Итог, раз в 10 минут:

  * `off` — файлов нет: бэкап не включён;
  * `unknown` — расписание запущено, удачного бэкапа ещё не было;
  * `ok`;
  * `stale` — последний удачный бэкап старше двух интервалов: служба не работает;
  * `failed` — последняя попытка бэкапа или проверка не удались.
  """

  @behaviour Kitsulan.Health.Check

  @events ~w(schedule backup check read-check restore-check)
  @default_interval_hours 24

  @impl true
  def name, do: :backup

  # До первой проверки — «неизвестно», а не «выключено»: файлов ещё не читали.
  @impl true
  def initial, do: %{evaluate(%{}, DateTime.utc_now()) | status: "unknown", checked_at: nil}

  @impl true
  def first_ms, do: 10_000

  @impl true
  def every_ms, do: 600_000

  @impl true
  def run, do: evaluate(read(dir()), DateTime.utc_now())

  @impl true
  def warning(%{status: "failed", problem: problem} = report) do
    "Бэкап: #{problem}. Последний удачный бэкап — #{report.last_backup_at || "не было"}. " <>
      "Журнал службы: docker compose -f deploy/compose.yaml logs backup."
  end

  def warning(%{status: "stale"} = report) do
    "Бэкап: последний удачный — #{report.last_backup_at || "не было"}, больше двух интервалов " <>
      "назад. Служба бэкапа работает? docker compose -f deploy/compose.yaml --profile backup ps."
  end

  def warning(_report), do: nil

  @doc "Каталог состояния бэкапа в каталоге данных ядра."
  @spec dir() :: Path.t()
  def dir, do: Path.join(Application.fetch_env!(:kitsulan, :data_dir), "backup-status")

  @doc false
  # Файлы событий: имя → `%{ключ => значение}`.
  @spec read(Path.t()) :: %{String.t() => %{String.t() => String.t()}}
  def read(dir) do
    for event <- @events,
        {:ok, text} <- [File.read(Path.join(dir, event))],
        into: %{},
        do: {event, parse(text)}
  end

  defp parse(text) do
    for line <- String.split(text, "\n", trim: true),
        [key, value] <- [String.split(line, "=", parts: 2)],
        into: %{},
        do: {String.trim(key), String.trim(value)}
  end

  @doc false
  @spec evaluate(map(), DateTime.t()) :: map()
  def evaluate(events, now) do
    checked_at = now |> DateTime.truncate(:second) |> DateTime.to_iso8601()
    backup = Map.get(events, "backup", %{})
    schedule = Map.get(events, "schedule", %{})
    interval = interval_hours(schedule, backup)
    last_ok = present(backup["last_ok_at"])

    report = %{
      interval_hours: interval,
      last_backup_at: last_ok,
      last_attempt_at: present(backup["at"]),
      last_check_at: present(events["check"]["at"]),
      last_read_check_at: present(events["read-check"]["at"]),
      last_restore_check_at: present(events["restore-check"]["at"]),
      checked_at: checked_at
    }

    cond do
      events == %{} ->
        Map.merge(report, %{status: "off"})

      problem = problem(events) ->
        Map.merge(report, %{status: "failed", problem: problem})

      older_than?(last_ok || present(schedule["at"]), now, 2 * interval) ->
        Map.put(report, :status, "stale")

      last_ok == nil ->
        Map.put(report, :status, "unknown")

      true ->
        Map.put(report, :status, "ok")
    end
  end

  # Что не удалось — по последним попыткам: бэкап, проверка, чтение, восстановление.
  defp problem(events) do
    Enum.find_value(
      [
        {"backup", "не удался шаг"},
        {"check", "хранилище не прошло проверку"},
        {"read-check", "данные хранилища не прочитались"},
        {"restore-check", "пробное восстановление не удалось, шаг"}
      ],
      fn {event, text} ->
        case events[event] do
          %{"status" => "failed"} = fields -> String.trim("#{text} #{fields["step"]}")
          _ -> nil
        end
      end
    )
  end

  defp interval_hours(schedule, backup) do
    with value when is_binary(value) <- schedule["interval_hours"] || backup["interval_hours"],
         {hours, ""} when hours > 0 <- Integer.parse(value) do
      hours
    else
      _ -> @default_interval_hours
    end
  end

  defp older_than?(nil, _now, _hours), do: false

  defp older_than?(at, now, hours) do
    case DateTime.from_iso8601(at) do
      {:ok, time, _offset} -> DateTime.diff(now, time, :hour) >= hours
      _ -> false
    end
  end

  defp present(nil), do: nil
  defp present(""), do: nil
  defp present(value), do: value
end
