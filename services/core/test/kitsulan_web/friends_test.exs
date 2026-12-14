defmodule KitsulanWeb.FriendsTest do
  @moduledoc "Р386: друзья и заявки."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Relationships.Friends
  alias Kitsulan.Relationship.V1, as: R

  alias KitsulanWeb.GatewayClient, as: Client

  @messages "kitsulan.message.v1.MessageService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp open(conn, token, user_id) do
    request = %D.OpenDirectChannelRequest{user_id: user_id}
    call(conn, "kitsulan.direct.v1.DirectService", "OpenDirectChannel", request, token: token)
  end

  defp dm(conn, token, channel_id, content, nonce \\ 0) do
    request = %M.SendMessageRequest{
      channel_id: channel_id,
      content: content,
      nonce: nonce
    }

    call(conn, @messages, "SendMessage", request, token: token)
  end

  defp block(conn, token, user_id, blocked) do
    request = %R.SetBlockedRequest{user_id: user_id, blocked: blocked}

    call(conn, "kitsulan.relationship.v1.RelationshipService", "SetBlocked", request,
      token: token
    )
  end

  defp event(client, kind, timeout \\ 2_000) do
    case Client.recv_until(
           client,
           &match?(%GW.ServerFrame{kind: {:event, %{kind: {^kind, _}}}}, &1),
           timeout
         ) do
      {client, %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {^kind, e}}}}} -> {client, seq, e}
      {client, :timeout} -> {client, nil, :timeout}
    end
  end

  defp register_wolf(conn, ctx) do
    invite = %G.CreateInviteRequest{guild_id: ctx.guild_id}

    {:ok, %{invite: %{code: code}}} =
      call(conn, "kitsulan.guild.v1.GuildService", "CreateInvite", invite, token: ctx.owner)

    register = %Id.RegisterRequest{
      username: "wolf",
      password: "пароль-волка",
      instance_invite: code
    }

    {:ok, wolf} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)
    wolf
  end

  defp change(c, token, target, action) do
    target = if is_binary(target), do: {:username, target}, else: {:user_id, target}
    action = if is_atom(action), do: {action, true}, else: action

    call(
      c.conn,
      "kitsulan.relationship.v1.RelationshipService",
      "ChangeFriendship",
      %R.ChangeFriendshipRequest{target: target, action: action},
      token: token
    )
  end

  test "заявка и принятие на всех устройствах, личный ник", c do
    {desk, _, _} = sync(c.port, c.owner)
    {phone, _, _} = sync(c.port, c.owner)
    {fox, _, _} = sync(c.port, c.user)
    assert {:ok, _} = change(c, c.owner, "fox", :request)

    for client <- [desk, phone] do
      assert {_, _, %{state: :FRIENDSHIP_STATE_OUTGOING, user: %{username: "fox"}}} =
               event(client, :friendship_updated)
    end

    assert {_, _, %{state: :FRIENDSHIP_STATE_INCOMING}} = event(fox, :friendship_updated)
    assert {:error, "not_found", _, _} = change(c, c.owner, c.user_id, :accept)
    assert {:ok, _} = change(c, c.user, c.owner_id, :accept)
    assert {:ok, _} = change(c, c.owner, c.user_id, {:nickname, " Рыжий "})
    {_, ready, _} = sync(c.port, c.owner)
    assert [%{state: :FRIENDSHIP_STATE_FRIEND, nickname: "Рыжий"}] = ready.friendships
    assert %{nickname: nil} = Friends.get(c.user_id, c.owner_id)
  end

  test "отмена, отказ, встречная заявка, блокировка", c do
    for actor <- [c.owner, c.user] do
      assert {:ok, _} = change(c, c.owner, c.user_id, :request)

      assert {:ok, _} =
               change(c, actor, if(actor == c.owner, do: c.user_id, else: c.owner_id), :remove)

      assert [] = Friends.list(c.owner_id)
    end

    assert {:ok, _} = change(c, c.owner, c.user_id, :request)
    assert {:ok, _} = change(c, c.user, c.owner_id, :request)
    assert Friends.friends?(c.owner_id, c.user_id)
    assert {:ok, _} = block(c.conn, c.user, c.owner_id, true)
    assert [] = Friends.list(c.owner_id)
    assert {:error, "not_found", _, _} = change(c, c.owner, c.user_id, :request)
    assert {:ok, _} = block(c.conn, c.user, c.owner_id, false)
    assert [] = Friends.list(c.user_id)
  end

  test "после выхода из гильдии друзья пишут, общие друзья дают право заявки", c do
    wolf = register_wolf(c.conn, c)
    id = wolf.user.user_id
    token = wolf.session.token
    assert {:ok, _} = change(c, c.owner, id, :request)
    assert {:ok, _} = change(c, token, c.owner_id, :accept)

    assert {:ok, _} =
             call(
               c.conn,
               "kitsulan.guild.v1.GuildService",
               "LeaveGuild",
               %G.LeaveGuildRequest{guild_id: c.guild_id},
               token: token
             )

    assert {:error, "not_found", _, _} = change(c, c.user, id, :request)
    assert {:ok, %{channel: %{channel_id: ch, can_send: true}}} = open(c.conn, c.owner, id)
    assert {:ok, _} = dm(c.conn, c.owner, ch, "привет")
    assert {:ok, _} = change(c, c.user, c.owner_id, :request)
    assert {:ok, _} = change(c, c.owner, c.user_id, :accept)
    assert {:ok, _} = change(c, c.user, id, :request)

    assert {:ok, %{mutual_friends: [%{username: "owner"}]}} =
             call(
               c.conn,
               "kitsulan.identity.v1.IdentityService",
               "GetUserProfile",
               %Id.GetUserProfileRequest{user_id: id}, token: c.user)

    known = %{account_version: Kitsulan.Account.version(c.owner_id)}
    {_, delta, _} = sync(c.port, c.owner, :PRESENCE_STATUS_UNSPECIFIED, known)
    assert Enum.any?(delta.direct_channels, &(&1.channel_id == ch and &1.can_send))
    assert Enum.any?(delta.friendships, &(&1.user_id == id))
    assert {:ok, _} = change(c, token, c.owner_id, :remove)
    {_, delta, _} = sync(c.port, c.owner, :PRESENCE_STATUS_UNSPECIFIED, known)
    assert Enum.any?(delta.direct_channels, &(&1.channel_id == ch and not &1.can_send))
    refute Enum.any?(delta.friendships, &(&1.user_id == id))
    assert {:ok, %{channel: %{can_send: false}}} = open(c.conn, c.owner, id)
    assert {:error, _, _, _} = dm(c.conn, c.owner, ch, "ещё")
  end
end
