defmodule KitsulanWeb.HealthControllerTest do
  use KitsulanWeb.ConnCase, async: true

  test "GET /health: база доступна, сборка описана", %{conn: conn} do
    body = conn |> get(~p"/health") |> json_response(200)

    assert %{"status" => "ok", "database" => "ok"} = body
    assert is_binary(body["version"]) and is_binary(body["commit"])
    assert is_boolean(body["dirty"]) and is_binary(body["built_at"])
  end
end
