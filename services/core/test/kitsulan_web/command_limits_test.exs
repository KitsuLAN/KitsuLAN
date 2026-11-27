defmodule KitsulanWeb.CommandLimitsTest do
  @moduledoc "Р150: предел изменяющих команд человека — общий для HTTP и мутаций; предел соединений."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.Message
  alias Kitsulan.Repo
  alias KitsulanWeb.GatewayClient, as: Client

  @messages "kitsulan.message.v1.MessageService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Свои пределы на тест; общие тестовые (config/test.exs) — вернуть после.
  defp limits(messages, changes) do
    previous = Application.get_env(:kitsulan, :command_limits)
    Application.put_env(:kitsulan, :command_limits, messages: messages, changes: changes)
    on_exit(fn -> Application.put_env(:kitsulan, :command_limits, previous) end)
  end

  defp say(conn, ctx, content) do
    request = %M.SendMessageRequest{channel_id: ctx.public, content: content}
    call(conn, @messages, "SendMessage", request, token: ctx.user)
  end

  defp mutate(client, id, kind) do
    client = send_kind(client, :mutation, %GW.Mutation{mutation_id: id, kind: kind})

    {client, %GW.ServerFrame{kind: {:mutation_result, result}}} =
      Client.recv_until(client, &match?(%GW.ServerFrame{kind: {:mutation_result, _}}, &1))

    {client, result}
  end

  defp messages_in(channel_id),
    do: Repo.aggregate(from(m in Message, where: m.channel_id == ^channel_id), :count)

  test "сообщения сверх ведра — RATE_LIMITED команды с временем ожидания", %{conn: conn} = ctx do
    limits({1, 60_000, 2}, {100, 1_000, 100})

    assert {:ok, _} = say(conn, ctx, "раз")
    assert {:ok, _} = say(conn, ctx, "два")
    assert {:error, "resource_exhausted", error, _} = say(conn, ctx, "три")
    assert error.rate_limit_scope == :RATE_LIMIT_SCOPE_COMMAND
    assert error.retry_after_ms > 0 and error.retry_after_ms <= 60_000
    assert messages_in(ctx.public) == 2
  end

  test "мутация сверх ведра: отказ не запоминается, тот же id позже выполняется",
       %{port: port} = ctx do
    limits({1, 300, 1}, {100, 1_000, 100})
    {user, _, _} = sync(port, ctx.user)

    send = fn text ->
      {:send_message, %M.SendMessageRequest{channel_id: ctx.public, content: text}}
    end

    {user, first} = mutate(user, 1, send.("раз"))
    assert first.error == nil

    {user, limited} = mutate(user, 2, send.("два"))
    assert limited.error.code == :ERROR_CODE_RATE_LIMITED
    assert limited.error.rate_limit_scope == :RATE_LIMIT_SCOPE_COMMAND

    Process.sleep(limited.error.retry_after_ms + 20)
    {_user, second} = mutate(user, 2, send.("два"))
    assert second.error == nil
    assert messages_in(ctx.public) == 2
  end

  test "чтение и отметки прочитанного предел не тратят", %{conn: conn} = ctx do
    limits({1, 60_000, 1}, {1, 60_000, 1})
    {:ok, %{message: message}} = say(conn, ctx, "одно")

    for _ <- 1..5 do
      history = %M.GetHistoryRequest{channel_id: ctx.public}
      assert {:ok, _} = call(conn, @messages, "GetHistory", history, token: ctx.user)

      ack = %M.AckReadRequest{channel_id: ctx.public, message_id: message.message_id}
      assert {:ok, _} = call(conn, @messages, "AckRead", ack, token: ctx.user)
    end
  end

  @tag env: [gateway: [connections_per_user: 2]]
  test "соединений шлюза сверх предела — закрытие 4010", %{port: port} = ctx do
    {_first, _, _} = sync(port, ctx.user)
    {_second, _, _} = sync(port, ctx.user)

    client = Client.connect(port)
    {client, _hello} = Client.recv(client)
    sync = %GW.Sync{token: ctx.user, protocol_version: 1}
    client = send_kind(client, :sync, sync)
    assert {_, {:closed, 4010}} = Client.recv(client)

    # У другого человека свой счёт.
    {_owner, _, _} = sync(port, ctx.owner)
  end
end
