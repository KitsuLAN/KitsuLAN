defmodule KitsulanWeb.MutationsTest do
  @moduledoc "Ш5.3г: мутации по шлюзу (Р89, Р104) — та же команда, что по HTTP, с идемпотентностью."
  use KitsulanWeb.ConnCase, async: false

  import Bitwise
  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.Message
  alias Kitsulan.Mutations
  alias Kitsulan.Relationship.V1, as: R
  alias Kitsulan.{Repo, Secret}
  alias KitsulanWeb.GatewayClient, as: Client

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp mutate(client, id, kind, issued_at_ms \\ 0) do
    mutation = %GW.Mutation{mutation_id: id, issued_at_ms: issued_at_ms, kind: kind}
    client = send_kind(client, :mutation, mutation)

    Client.recv_until(client, &match?(%GW.ServerFrame{kind: {:mutation_result, _}}, &1))
    |> case do
      {client, %GW.ServerFrame{seq: 0, kind: {:mutation_result, result}}} -> {client, result}
    end
  end

  defp messages_in(channel_id),
    do: Repo.aggregate(from(m in Message, where: m.channel_id == ^channel_id), :count)

  test "сообщение мутацией: ответ команды, повтор — тот же ответ без второго сообщения",
       %{port: port} = ctx do
    {user, _, _} = sync(port, ctx.user)
    send = {:send_message, %M.SendMessageRequest{channel_id: ctx.public, content: "мутацией"}}
    id = (1 <<< 63) + 5

    {user, first} = mutate(user, id, send)
    assert first.mutation_id == id and first.error == nil
    response = M.SendMessageResponse.decode(first.response)
    assert response.message.content == "мутацией"

    # Повтор после обрыва — сохранённый ответ, команда не выполняется снова.
    {_user, again} = mutate(user, id, send)
    assert again == first
    assert messages_in(ctx.public) == 1
  end

  test "отказ команды приходит ошибкой контракта и тоже запоминается", %{port: port} = ctx do
    {user, _, _} = sync(port, ctx.user)

    # В тайный канал участник писать не может — как и по HTTP.
    send = {:send_message, %M.SendMessageRequest{channel_id: ctx.secret, content: "нельзя"}}

    {user, refused} = mutate(user, 7, send)
    assert refused.response == "" and refused.error.code == :ERROR_CODE_PERMISSION_DENIED
    assert {_user, ^refused} = mutate(user, 7, send)
  end

  test "мутация старше срока журнала отклоняется", %{port: port} = ctx do
    {user, _, _} = sync(port, ctx.user)
    long_ago = System.os_time(:millisecond) - 31 * 86_400_000
    block = {:set_blocked, %R.SetBlockedRequest{user_id: ctx.owner_id, blocked: true}}

    {_user, old} = mutate(user, 9, block, long_ago)
    assert old.error.code == :ERROR_CODE_INVALID_ARGUMENT
    assert [%{field: "issued_at_ms"}] = old.error.field_violations
  end

  test "до Sync мутации нет — закрытие, как у прочих кадров сессии", %{port: port} do
    client = Client.connect(port)
    {client, _hello} = Client.recv(client)
    client = send_kind(client, :mutation, %GW.Mutation{mutation_id: 1})
    assert {_, {:closed, 4002}} = Client.recv(client)
  end

  defp fingerprint(kind, %module{} = request),
    do: Secret.hash([Atom.to_string(kind), module.encode(request)])

  test "тот же id с другим телом — отказ, а не чужой ответ", %{port: port} = ctx do
    {user, _, _} = sync(port, ctx.user)
    first = {:send_message, %M.SendMessageRequest{channel_id: ctx.public, content: "раз"}}
    other = {:send_message, %M.SendMessageRequest{channel_id: ctx.public, content: "два"}}

    {user, sent} = mutate(user, 11, first)
    assert sent.error == nil

    {_user, refused} = mutate(user, 11, other)
    assert refused.error.code == :ERROR_CODE_INVALID_ARGUMENT
    assert [%{field: "mutation_id"}] = refused.error.field_violations
    assert messages_in(ctx.public) == 1
  end

  test "копия, пришедшая, пока первая выполняется, ждёт её ответа и не выполняется сама",
       %{port: port} = ctx do
    {user, _, _} = sync(port, ctx.user)
    request = %M.SendMessageRequest{channel_id: ctx.public, content: "один раз"}
    id = 21

    # Первая копия — по другому соединению: заявка занята, ответа ещё нет.
    assert :claimed =
             Mutations.claim(
               ctx.user_id,
               0,
               id,
               :send_message,
               fingerprint(:send_message, request)
             )

    stored = %GW.MutationResult{mutation_id: id, response: "ответ первой"}

    Task.start(fn ->
      Process.sleep(300)
      Mutations.complete(ctx.user_id, 0, id, GW.MutationResult.encode(stored))
    end)

    {_user, result} = mutate(user, id, {:send_message, request})
    assert result == stored
    assert messages_in(ctx.public) == 0
  end

  test "заявка без ответа дольше 30 с занимается снова", %{port: port} = ctx do
    {user, _, _} = sync(port, ctx.user)
    request = %M.SendMessageRequest{channel_id: ctx.public, content: "после сбоя"}
    id = 31

    :claimed =
      Mutations.claim(ctx.user_id, 0, id, :send_message, fingerprint(:send_message, request))

    # Выполнявший процесс пропал: заявка повисла.
    long_ago = DateTime.add(DateTime.utc_now(), -31, :second)

    Repo.update_all(from(r in Mutations.Row, where: r.user_id == ^ctx.user_id),
      set: [inserted_at: long_ago]
    )

    {_user, result} = mutate(user, id, {:send_message, request})
    assert result.error == nil
    assert messages_in(ctx.public) == 1
  end
end
