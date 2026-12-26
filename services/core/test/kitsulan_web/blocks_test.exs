defmodule KitsulanWeb.BlocksTest do
  @moduledoc "Ш4б: блокировки (Р25) — по времени действия (Р23), видны только блокирующему, Р49."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages
  alias Kitsulan.Relationship.V1, as: R

  @relationships "kitsulan.relationship.v1.RelationshipService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp block(conn, token, user_id, blocked, at \\ 0) do
    request = %R.SetBlockedRequest{user_id: user_id, blocked: blocked, issued_at_ms: at}
    call(conn, @relationships, "SetBlocked", request, token: token)
  end

  test "блокировку видят только устройства блокирующего; Ready несёт её и человека",
       %{conn: conn, port: port} = ctx do
    {desk, _, _} = sync(port, ctx.owner)
    {fox, _, _} = sync(port, ctx.user)

    {:ok, %{blocked: true, applied: true}} = block(conn, ctx.owner, ctx.user_id, true)

    {_desk, %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {:block_updated, e}}}}} =
      next_event(desk)

    assert seq > 0 and {e.user_id, e.blocked} == {ctx.user_id, true}

    # Обезличенный сброс кеша профилей не выдаёт пользователя и вид изменения.
    assert {fox, %GW.ServerFrame{kind: {:event, %{kind: {:profile_invalidated, %{user_id: 0}}}}}} =
             next_event(fox)

    assert {_fox, :timeout} = next_event(fox, 300)

    {_phone, ready, _} = sync(port, ctx.owner)
    assert [%{user_id: user_id}] = ready.blocks
    assert user_id == ctx.user_id
    assert Enum.map(ready.users, & &1.username) == ["fox"]
  end

  test "по времени действия: старое не применяется, будущее — время сервера",
       %{conn: conn} = ctx do
    now = System.os_time(:millisecond)
    {:ok, %{applied: true}} = block(conn, ctx.owner, ctx.user_id, true, now - 10_000)

    # Запоздавшая разблокировка с другого устройства.
    assert {:ok, %{applied: false, blocked: true}} =
             block(conn, ctx.owner, ctx.user_id, false, now - 20_000)

    {:ok, %{applied: true, blocked: false}} =
      block(conn, ctx.owner, ctx.user_id, false, now + 3_600_000)

    # Будущее записано временем сервера — правка «сейчас» его перебивает.
    {:ok, %{applied: true, blocked: true}} = block(conn, ctx.owner, ctx.user_id, true)
  end

  test "себя — INVALID_ARGUMENT, неизвестного — NOT_FOUND", %{conn: conn} = ctx do
    assert {:error, "invalid_argument", _, _} = block(conn, ctx.user, ctx.user_id, true)
    assert {:error, "not_found", _, _} = block(conn, ctx.user, 4_242_424_242, true)
  end

  test "упоминания заблокированного не в счёт — и при отправке, и при пересчёте (Р49)",
       %{conn: conn} = ctx do
    mentions = fn ->
      {:ok, view} = Messages.read_state(ctx.guild_id, ctx.owner_id, ctx.public)
      view.mention_count
    end

    {:ok, _} = block(conn, ctx.owner, ctx.user_id, true)
    say(conn, ctx.user, ctx.public, "<@#{ctx.owner_id}> ау")
    assert mentions.() == 0

    ack = %M.AckReadRequest{channel_id: ctx.public, message_id: 0}

    {:ok, %{read_state: %{mention_count: 0}}} =
      call(conn, "kitsulan.message.v1.MessageService", "AckRead", ack, token: ctx.owner)

    # Сняли блокировку — пересчёт снова видит упоминание.
    {:ok, _} = block(conn, ctx.owner, ctx.user_id, false)

    {:ok, %{read_state: %{mention_count: 1}}} =
      call(conn, "kitsulan.message.v1.MessageService", "AckRead", ack, token: ctx.owner)
  end
end
