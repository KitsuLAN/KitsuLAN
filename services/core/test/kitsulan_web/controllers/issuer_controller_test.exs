defmodule KitsulanWeb.IssuerControllerTest do
  @moduledoc "Р344: подписант паспортов по HTTP — для Kitsunebi без общего тома (Kubernetes)."
  use KitsulanWeb.ConnCase, async: true

  test "GET /.well-known/kitsulan-issuer: строка подписанта, как в файле для Kitsunebi", %{
    conn: conn
  } do
    conn = get(conn, "/.well-known/kitsulan-issuer")

    assert response(conn, 200) == Kitsulan.Files.issuer() <> "\n"
    assert response(conn, 200) =~ ~r/^kitsulan:[0-9a-f]{64}\n$/
    assert ["text/plain" <> _] = get_resp_header(conn, "content-type")
  end
end
