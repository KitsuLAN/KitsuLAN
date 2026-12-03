defmodule KitsulanWeb.ClusterDrainTest do
  @moduledoc """
  Р343: плавная остановка узла — соединение шлюза получает `Reconnect` с паузой и закрывается;
  места кластера заново заявляют голосовые подключения, процесс места — данными-командами.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias KitsulanWeb.GatewayClient, as: Client

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  test "остановка узла: клиенту — Reconnect с паузой, затем закрытие", %{port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)

    [connection] =
      for {pid, _} <- Registry.lookup(KitsulanWeb.Gateway.Connections, ctx.user_id), do: pid

    send(connection, {:drain, 1_234})

    {fox, %GW.ServerFrame{kind: {:reconnect, %GW.Reconnect{delay_ms: 1_234}}}} = Client.recv(fox)
    assert {_, {:closed, 4000}} = Client.recv(fox)
  end

  test "команда места — данными: модуль, функция, аргументы", ctx do
    assert {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    assert state.guild.id == ctx.guild_id

    assert {:ok, :pong} =
             Kitsulan.Guilds.Server.run(ctx.guild_id, {__MODULE__, :ping, [:pong]})
  end

  def ping(state, reply), do: {:ok, reply, state, []}
end
