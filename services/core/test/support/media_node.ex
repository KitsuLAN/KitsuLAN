defmodule KitsulanWeb.TestMedia do
  import ExUnit.Callbacks

  defmodule MediaNode do
    import Phoenix.ConnTest, only: []
    use Plug.Router
    plug :match
    plug :dispatch

    put "/v1/ns/:ns/blob" do
      {:ok, bytes, conn} = read_body(conn, length: 32 * 1024 * 1024)
      [_] = get_req_header(conn, "authorization")
      hex = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
      :ets.insert(:test_media_objects, {{ns, hex}, bytes})
      reply(conn, %{blake3: hex})
    end

    get "/v1/ns/:ns/blob/:hex" do
      ["Bearer " <> _] = get_req_header(conn, "authorization")
      ["bytes=" <> range] = get_req_header(conn, "range")
      [first, last] = String.split(range, "-") |> Enum.map(&String.to_integer/1)

      case :ets.lookup(:test_media_objects, {ns, hex}) do
        [{_, bytes}] -> send_resp(conn, 206, binary_part(bytes, first, last - first + 1))
        [] -> send_resp(conn, 404, "")
      end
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
    :ets.new(:test_media_objects, [:named_table, :public])
    {:ok, server} = Bandit.start_link(plug: MediaNode, port: 0, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    old = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")
    on_exit(fn -> Application.put_env(:kitsulan, :files_url, old) end)
  end
end
