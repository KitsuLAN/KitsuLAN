defmodule KitsulanWeb.ReadyControllerTest do
  @moduledoc "`/readyz` (Ш9б): база пишет, настроенные службы отвечают."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query

  test "GET /readyz: база принимает запись, не настроенное — не мешает", %{conn: conn} do
    # Бэкап проверен — «выключено», а не «ещё не проверяли».
    %{status: "off"} = Kitsulan.Health.check_now(:backup)
    body = conn |> get(~p"/readyz") |> json_response(200)

    # Кластера в тестах нет — копия одна и вступила сразу (Р355).
    assert %{"status" => "ready", "database" => "ok", "files" => "off", "cluster" => "off"} = body
    assert Kitsulan.Cluster.Member.joined?()

    # Состояние сервера (Р296, Р297): сверка часов в тестах выключена, бэкапа нет — готовности не
    # мешают; списков (ответ каждого источника) здесь нет.
    assert %{"clock" => %{"status" => "off"}, "backup" => %{"status" => "off"}, "disk" => disk} =
             body["health"]

    assert disk["status"] in ["unknown", "ok", "low"]
    refute Map.has_key?(body["health"]["clock"], "sources")
    assert is_binary(body["commit"])
    assert is_integer(body["started_at"])

    assert [%DateTime{}] =
             Kitsulan.Repo.all(from p in "readiness_probe", select: p.checked_at)

    # Второй раз — та же строка, а не новая.
    again = conn |> recycle() |> get(~p"/readyz") |> json_response(200)
    assert again["started_at"] == body["started_at"]
    assert Kitsulan.Repo.aggregate("readiness_probe", :count) == 1
  end

  test "GET /readyz: Kitsunebi настроен, но не отвечает — 503 и что именно", %{conn: conn} do
    previous =
      {Application.get_env(:kitsulan, :files_url),
       Application.get_env(:kitsulan, :files_internal_url)}

    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:1")
    Application.put_env(:kitsulan, :files_internal_url, "http://127.0.0.1:1")

    on_exit(fn ->
      {url, internal} = previous
      Application.put_env(:kitsulan, :files_url, url)
      Application.put_env(:kitsulan, :files_internal_url, internal)
    end)

    assert %{"status" => "not_ready", "database" => "ok", "files" => "unavailable"} =
             conn |> get(~p"/readyz") |> json_response(503)
  end
end
