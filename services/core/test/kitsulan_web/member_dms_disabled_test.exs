defmodule KitsulanWeb.MemberDmsDisabledTest do
  @moduledoc """
  «Запретить личные сообщения от участников» (Р364, паритет 2.3): такое сообщество не считается общим для
  личных (Р25, Р50) — писать и звонить нельзя, открыть канал можно, причина отказа — от сообщества, не от
  блокировки.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Relationship.V1, as: R
  alias KitsulanWeb.GatewayClient, as: Client

  @direct "kitsulan.direct.v1.DirectService"
  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp open(conn, token, user_id) do
    call(conn, @direct, "OpenDirectChannel", %D.OpenDirectChannelRequest{user_id: user_id},
      token: token
    )
  end

  defp dm(conn, token, channel_id, content) do
    request = %M.SendMessageRequest{channel_id: channel_id, content: content}
    call(conn, "kitsulan.message.v1.MessageService", "SendMessage", request, token: token)
  end

  defp ring(conn, token, channel_id) do
    call(conn, @direct, "RingDirectCall", %D.RingDirectCallRequest{channel_id: channel_id},
      token: token
    )
  end

  defp member_dms(conn, ctx, disabled) do
    request = %G.UpdateGuildRequest{guild_id: ctx.guild_id, member_dms_disabled: disabled}
    call(conn, @guilds, "UpdateGuild", request, token: ctx.owner)
  end

  defp can_send(client) do
    case Client.recv_until(
           client,
           &match?(%GW.ServerFrame{kind: {:event, %{kind: {:direct_channel_updated, _}}}}, &1),
           2_000
         ) do
      {client, %GW.ServerFrame{kind: {:event, %{kind: {_, %{channel: channel}}}}}} ->
        {client, channel.can_send}

      {client, :timeout} ->
        {client, :timeout}
    end
  end

  test "запрет: писать и звонить нельзя, открыть можно; другое общее сообщество снимает запрет",
       %{conn: conn, port: port} = ctx do
    {:ok, %{channel: %{channel_id: channel_id}}} = open(conn, ctx.owner, ctx.user_id)
    {:ok, _} = dm(conn, ctx.owner, channel_id, "привет")
    {fox, _, _} = sync(port, ctx.user)

    {:ok, %{guild: %{member_dms_disabled: true}}} = member_dms(conn, ctx, true)
    {fox, false} = can_send(fox)

    for token <- [ctx.owner, ctx.user] do
      assert {:error, "permission_denied", %{reason: :ERROR_REASON_MEMBER_DMS_DISABLED}, _} =
               dm(conn, token, channel_id, "ты тут?")
    end

    assert {:error, "permission_denied", %{reason: :ERROR_REASON_MEMBER_DMS_DISABLED}, _} =
             ring(conn, ctx.owner, channel_id)

    # Канал открывается, но с can_send: false (Р50).
    {:ok, %{channel: %{channel_id: ^channel_id, can_send: false}}} =
      open(conn, ctx.user, ctx.owner_id)

    # Заблокировали — причина та же: о блокировке собеседник не узнаёт (Р25).
    block = %R.SetBlockedRequest{user_id: ctx.owner_id, blocked: true}
    relationships = "kitsulan.relationship.v1.RelationshipService"
    {:ok, _} = call(conn, relationships, "SetBlocked", block, token: ctx.user)

    assert {:error, "permission_denied", %{reason: :ERROR_REASON_MEMBER_DMS_DISABLED}, _} =
             dm(conn, ctx.owner, channel_id, "а так?")

    {:ok, _} = call(conn, relationships, "SetBlocked", %{block | blocked: false}, token: ctx.user)

    # Ещё одно общее сообщество без запрета — писать снова можно.
    {:ok, %{guild: second}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Вторая"}, token: ctx.user)

    invite = %G.CreateInviteRequest{guild_id: second.guild_id}
    {:ok, %{invite: invite}} = call(conn, @guilds, "CreateInvite", invite, token: ctx.user)

    {:ok, _} =
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
        token: ctx.owner
      )

    {_fox, true} = can_send(fox)
    {:ok, _} = dm(conn, ctx.owner, channel_id, "снова можно")
  end

  test "снятие запрета возвращает личные; смена — в журнале действий",
       %{conn: conn, port: port} = ctx do
    {:ok, %{channel: %{channel_id: channel_id}}} = open(conn, ctx.owner, ctx.user_id)
    {:ok, _} = member_dms(conn, ctx, true)
    # Канал пока виден только открывшему.
    {owner, _, _} = sync(port, ctx.owner)

    {:ok, %{guild: %{member_dms_disabled: false}}} = member_dms(conn, ctx, false)
    {_owner, true} = can_send(owner)
    {:ok, _} = dm(conn, ctx.owner, channel_id, "привет")

    {:ok, %{entries: [enabled, disabled | _]}} =
      call(conn, @guilds, "ListAuditLog", %G.ListAuditLogRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    for {entry, old, new} <- [{enabled, "true", "false"}, {disabled, "false", "true"}] do
      assert %{action: :AUDIT_ACTION_GUILD_UPDATE} = entry

      assert %{old_json: ^old, new_json: ^new} =
               Enum.find(entry.changes, &(&1.key == "member_dms_disabled"))
    end
  end
end
