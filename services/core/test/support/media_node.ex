defmodule KitsulanWeb.TestMedia do
  import ExUnit.Callbacks

  defmodule MediaNode do
    import Phoenix.ConnTest, only: []
    use Plug.Router
    plug :match
    plug :dispatch

    put "/v1/ns/:ns/blob" do
      {:ok, bytes, conn} = read_body(conn)
      [_] = get_req_header(conn, "authorization")
      reply(conn, %{blake3: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)})
    end

    post "/v1/ns/:ns/previews" do
      {:ok, body, conn} = read_body(conn)
      %{"url" => "https://example.org/icon.png"} = Jason.decode!(body)
      reply(conn, %{type: "image", image: %{blake3: String.duplicate("c", 64)}})
    end

    post "/v1/ns/:ns/blob/:hex/ref" do
      reply(conn, %{mime: "image/png", size: 12, meta: %{width: 48, height: 48}})
    end

    defp reply(conn, body),
      do: conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(body))
  end

  def node_for_media do
    {:ok, server} = Bandit.start_link(plug: MediaNode, port: 0, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    old = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")
    on_exit(fn -> Application.put_env(:kitsulan, :files_url, old) end)
  end
end
