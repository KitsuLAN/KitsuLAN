defmodule KitsulanWeb.GatewayClientTest do
  @moduledoc "Тестовый клиент шлюза: несколько клиентов в одном процессе теста."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias KitsulanWeb.GatewayClient, as: Client

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp message(client, content) do
    Client.recv_until(
      client,
      &match?(
        %GW.ServerFrame{
          kind: {:event, %{kind: {:message_created, %{message: %{content: ^content}}}}}
        },
        &1
      )
    )
  end

  # Сокет Mint (`active: :once`) взводится снова, только когда его сообщение
  # разобрано. Подъём WebSocket второго клиента, выбросивший сообщение
  # первого, оглушал первый до конца теста — так терялось «печатает…» в
  # `DirectTest`, когда кадр собеседнику приходил во время `sync` владельца.
  test "подъём второго клиента не теряет кадры первого", %{conn: conn, port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    socket = Mint.HTTP.get_socket(fox.conn)

    say(conn, ctx.owner, ctx.public, "раз")

    # Сообщение сокета лисы лежит в ящике, пока владелец подключается.
    assert_receive {:tcp, ^socket, _} = data, 2_000
    send(self(), data)
    {_owner, _, _} = sync(port, ctx.owner)

    assert {fox, %GW.ServerFrame{}} = message(fox, "раз")
    say(conn, ctx.owner, ctx.public, "два")
    assert {_fox, %GW.ServerFrame{}} = message(fox, "два")
  end
end
