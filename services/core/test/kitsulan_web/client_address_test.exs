defmodule KitsulanWeb.ClientAddressTest do
  @moduledoc "Ш7б: адрес клиента из `X-Real-IP` — только от доверенного прокси."
  use ExUnit.Case, async: false

  import Plug.Test, only: [conn: 2]
  import Plug.Conn, only: [put_req_header: 3]

  alias KitsulanWeb.ClientAddress
  alias KitsulanWeb.ClientAddress.Proxies

  setup do
    previous = Application.get_env(:kitsulan, :trusted_proxies)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:kitsulan, :trusted_proxies, previous),
        else: Application.delete_env(:kitsulan, :trusted_proxies)

      Proxies.refresh()
    end)
  end

  defp from(remote, header) do
    conn(:get, "/health")
    |> Map.put(:remote_ip, remote)
    |> then(&if(header, do: put_req_header(&1, "x-real-ip", header), else: &1))
    |> ClientAddress.call([])
    |> Map.fetch!(:remote_ip)
  end

  defp trust(entries) do
    Application.put_env(:kitsulan, :trusted_proxies, entries)
    Proxies.refresh()
  end

  test "IPv4 через IPv6 — как IPv4: и сам адрес, и проверка прокси, и заголовок" do
    trust([])
    assert from({0, 0, 0, 0, 0, 0xFFFF, 0xC0A8, 0x6B01}, nil) == {192, 168, 107, 1}

    trust(["172.20.0.0/16"])
    assert from({0, 0, 0, 0, 0, 0xFFFF, 0xAC14, 0x0005}, "::ffff:203.0.113.7") == {203, 0, 113, 7}
  end

  test "без доверенных прокси заголовок не верится" do
    trust([])
    assert from({172, 20, 0, 5}, "203.0.113.7") == {172, 20, 0, 5}
  end

  test "сеть, адрес и имя службы; чужому — нет; мусор в заголовке — адрес соединения" do
    trust(["172.16.0.0/12", "10.1.2.3", "localhost"])

    assert from({172, 20, 0, 5}, "203.0.113.7") == {203, 0, 113, 7}
    assert from({10, 1, 2, 3}, "2001:db8::1") == {8193, 3512, 0, 0, 0, 0, 0, 1}
    assert from({127, 0, 0, 1}, "198.51.100.2") == {198, 51, 100, 2}

    assert from({192, 168, 1, 50}, "203.0.113.7") == {192, 168, 1, 50}
    assert from({10, 1, 2, 4}, "203.0.113.7") == {10, 1, 2, 4}
    assert from({172, 20, 0, 5}, "не адрес") == {172, 20, 0, 5}
    assert from({172, 20, 0, 5}, nil) == {172, 20, 0, 5}
  end

  test "разбор сетей" do
    assert Proxies.parse_network("10.0.0.0/8") == {:ok, {{10, 0, 0, 0}, 8}}
    assert Proxies.parse_network("::1") == {:ok, {{0, 0, 0, 0, 0, 0, 0, 1}, 128}}
    assert Proxies.parse_network("10.0.0.0/33") == :error
    assert Proxies.parse_network("edge") == :error
  end
end
