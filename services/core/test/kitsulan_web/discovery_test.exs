defmodule KitsulanWeb.DiscoveryTest do
  use KitsulanWeb.ConnCase, async: false

  test "публичное обнаружение не доверяет Host, поддерживает делегирование и CORS", %{conn: conn} do
    previous = Application.get_env(:kitsulan, :discovery_url)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:kitsulan, :discovery_url, previous),
        else: Application.delete_env(:kitsulan, :discovery_url)
    end)

    Application.delete_env(:kitsulan, :discovery_url)
    path = "/.well-known/kitsulan"
    result = conn |> put_req_header("origin", "https://client.example.org") |> get(path)
    assert json_response(result, 200) == %{"version" => 1, "base_url" => "/"}
    assert get_resp_header(result, "access-control-allow-origin") == ["*"]
    Application.put_env(:kitsulan, :discovery_url, "https://edge.example.org:8443/chat")
    assert json_response(get(conn, path), 200)["base_url"] == "https://edge.example.org:8443/chat"
  end
end
