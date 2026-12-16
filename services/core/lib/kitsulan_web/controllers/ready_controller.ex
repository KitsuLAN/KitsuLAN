defmodule KitsulanWeb.ReadyController do
  @moduledoc """
  `GET /readyz` — готов ли сервер работать (Ш9б), а не только жив ли он (`/health`): база принимает
  запись, Kitsunebi и LiveKit отвечают, если они настроены; копия кластера вступила в состав (Р355:
  `cluster` — `joining`, пока связывается с соседями и получает их присутствие; без кластера — `off`). Для Compose, мониторинга и
  администратора на `127.0.0.1` хоста; край наружу её не пропускает — каждый вызов пишет в базу.

  200 — всё готово; 503 — нет, и в теле видно, что именно (`unavailable`). `off` — служба не
  настроена, готовности не мешает. `health` — итоги проверок состояния (`Kitsulan.Health`: часы,
  место на диске, бэкап — Р296, Р297): готовности не мешают и они.
  """

  use KitsulanWeb, :controller

  @timeout_ms 2_000

  def show(conn, _params) do
    checks =
      [database: &database/0, files: &files/0, voice: &voice/0, cluster: &cluster/0]
      |> Enum.map(fn {name, check} -> {name, Task.async(check)} end)
      |> Map.new(fn {name, task} ->
        case Task.yield(task, @timeout_ms) || Task.shutdown(task, :brutal_kill) do
          {:ok, result} -> {name, result}
          _ -> {name, "unavailable"}
        end
      end)

    ready = Enum.all?(checks, fn {_name, result} -> result in ["ok", "off"] end)

    conn
    |> put_status(if ready, do: :ok, else: :service_unavailable)
    |> json(
      Kitsulan.BuildInfo.info()
      |> Map.merge(checks)
      |> Map.put(:started_at, :persistent_term.get({Kitsulan.Application, :started_at}))
      |> Map.put(:health, health())
      |> Map.put(:status, if(ready, do: "ready", else: "not_ready"))
    )
  end

  # Без списков (ответ каждого источника времени) — они в `kitsulan-admin status`.
  defp health do
    Map.new(Kitsulan.Health.report(), fn {name, report} ->
      {name, Map.reject(report, fn {_key, value} -> is_list(value) end)}
    end)
  end

  defp database do
    Ecto.Adapters.SQL.query!(
      Kitsulan.Repo,
      "INSERT INTO readiness_probe (id, checked_at) VALUES (1, now()) " <>
        "ON CONFLICT (id) DO UPDATE SET checked_at = excluded.checked_at",
      [],
      timeout: @timeout_ms
    )

    "ok"
  rescue
    _ -> "unavailable"
  end

  defp files, do: status(Kitsulan.Files.ready(@timeout_ms))
  defp voice, do: status(Kitsulan.Voice.LiveKit.ready(@timeout_ms))

  # Копия кластера, ещё не вступившая в состав, мест не берёт (Р355): раскатка не остановит старую копию.
  defp cluster do
    cond do
      not Kitsulan.Cluster.enabled?() -> "off"
      Kitsulan.Cluster.Member.joined?() -> "ok"
      true -> "joining"
    end
  end

  defp status(:ok), do: "ok"
  defp status(:off), do: "off"
  defp status(:unavailable), do: "unavailable"
end
