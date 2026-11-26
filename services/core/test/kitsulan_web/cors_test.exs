defmodule KitsulanWeb.CorsTest do
  use KitsulanWeb.ConnCase, async: true

  alias Kitsulan.Instance.V1, as: Inst

  @info "/rpc/kitsulan.instance.v1.InstanceService/GetInstanceInfo"

  test "предварительный запрос браузера — 204 с разрешениями, команда не выполняется",
       %{conn: conn} do
    conn =
      conn
      |> put_req_header("origin", "tauri://localhost")
      |> put_req_header("access-control-request-method", "POST")
      |> put_req_header("access-control-request-headers", "authorization, content-type")
      |> options(@info)

    assert conn.status == 204
    assert get_resp_header(conn, "access-control-allow-origin") == ["*"]

    assert get_resp_header(conn, "access-control-allow-headers") == [
             "authorization, content-type"
           ]

    assert get_resp_header(conn, "access-control-allow-methods") == ["GET, POST, OPTIONS"]
  end

  test "ответ команды разрешён любому адресу — и успех, и ошибка", %{conn: conn} do
    conn = put_req_header(conn, "origin", "http://localhost:4173")

    ok =
      conn
      |> put_req_header("content-type", "application/proto")
      |> post(@info, Inst.GetInstanceInfoRequest.encode(%Inst.GetInstanceInfoRequest{}))

    assert ok.status == 200
    assert get_resp_header(ok, "access-control-allow-origin") == ["*"]

    denied =
      post(
        put_req_header(conn, "content-type", "application/proto"),
        "/rpc/kitsulan.guild.v1.GuildService/CreateGuild",
        ""
      )

    assert denied.status == 401
    assert get_resp_header(denied, "access-control-allow-origin") == ["*"]
  end
end
