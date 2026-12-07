# Поддельный Kitsunebi с обменом паспорта на короткий ключ (Р366): ключ — «k» и номер обмена.
defmodule Kitsulan.Files.FakeKeyNode do
  @moduledoc false
  use Plug.Router

  plug :match
  plug :dispatch

  post "/v1/ns/:ns/key" do
    [passport] = get_req_header(conn, "kitsunebi-passport")
    [_, payload, _] = String.split(passport, ".")
    claims = payload |> Base.url_decode64!(padding: false) |> Jason.decode!()
    number = Agent.get_and_update(:fake_key_node, &{length(&1) + 1, [{ns, claims} | &1]})

    if Application.get_env(:kitsulan, :fake_key_node_down) do
      send_resp(conn, 404, "")
    else
      key = String.pad_trailing("k#{number}", 64, "x")
      body = Jason.encode!(%{key: key, expires_at: claims["exp"]})
      conn |> put_resp_content_type("application/json") |> send_resp(200, body)
    end
  end

  match _ do
    send_resp(conn, 404, "")
  end
end

defmodule Kitsulan.Files.NodeKeyTest do
  @moduledoc "Короткий ключ узла Kitsunebi в адресах, которые строит ядро (Р366)."
  use ExUnit.Case, async: false

  alias Kitsulan.Files

  setup do
    {:ok, _} = Agent.start_link(fn -> [] end, name: :fake_key_node)

    {:ok, server} =
      Bandit.start_link(plug: Kitsulan.Files.FakeKeyNode, port: 0, startup_log: false)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    previous = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")

    on_exit(fn ->
      Application.put_env(:kitsulan, :files_url, previous)
      Application.delete_env(:kitsulan, :fake_key_node_down)
    end)

    %{base: "http://127.0.0.1:#{port}"}
  end

  defp exchanges, do: Agent.get(:fake_key_node, &Enum.reverse/1)

  @png String.duplicate("aa", 32)
  @gif String.duplicate("bb", 32)

  test "картинки гостя — с одним ключом на весь kitsulan:instance, обмен — раз", ctx do
    {:ok, png} = Files.public_image(Base.decode16!(@png, case: :lower))
    {:ok, gif} = Files.public_image(Base.decode16!(@gif, case: :lower))

    key = String.pad_trailing("k1", 64, "x")
    assert png.url == "#{ctx.base}/v1/ns/kitsulan:instance/blob/#{@png}?key=#{key}"
    assert gif.url == "#{ctx.base}/v1/ns/kitsulan:instance/blob/#{@gif}?key=#{key}"
    assert png.expires_at == gif.expires_at

    assert [{"kitsulan:instance", claims}] = exchanges()

    assert %{
             "sub" => "guest",
             "namespace" => "kitsulan:instance",
             "action" => "cas:download",
             "resource" => "*"
           } = claims

    assert claims["exp"] == png.expires_at

    # Окно — 20 минут, срок — час от его начала: у копий ядра в одном окне ключ один.
    assert rem(claims["exp"], 1200) == 0 and claims["iat"] == claims["exp"] - 3600
  end

  @tag :capture_log
  test "узел ключ не дал — паспорт на этот файл; снова спрашивает не раньше чем через минуту" do
    Application.put_env(:kitsulan, :fake_key_node_down, true)

    {:ok, png} = Files.public_image(Base.decode16!(@png, case: :lower))
    {:ok, _gif} = Files.public_image(Base.decode16!(@gif, case: :lower))

    [_, passport] = String.split(png.url, "?passport=")
    [_, payload, _] = String.split(passport, ".")
    claims = payload |> Base.url_decode64!(padding: false) |> Jason.decode!()
    assert %{"sub" => "guest", "resource" => "blake3:" <> @png} = claims
    assert length(exchanges()) == 1
  end

  test "снимок файла жалобы — ключ на этот файл с id администратора", ctx do
    {:ok, url} = Files.admin_download(77, "kitsulan:guild:5", @png)

    assert url ==
             "#{ctx.base}/v1/ns/kitsulan:guild:5/blob/#{@png}?key=#{String.pad_trailing("k1", 64, "x")}"

    assert [{"kitsulan:guild:5", claims}] = exchanges()
    assert %{"sub" => "77", "action" => "cas:download", "resource" => "blake3:" <> @png} = claims
  end

  @tag :capture_log
  test "снимок файла жалобы: узел ключ не дал — паспорт", ctx do
    Application.put_env(:kitsulan, :fake_key_node_down, true)
    {:ok, url} = Files.admin_download(77, "kitsulan:guild:5", @png)
    assert String.starts_with?(url, "#{ctx.base}/v1/ns/kitsulan:guild:5/blob/#{@png}?passport=")
  end
end
