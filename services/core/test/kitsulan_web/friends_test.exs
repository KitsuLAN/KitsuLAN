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
               %Id.GetUserProfileRequest{user_id: id},
               token: c.user
             )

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

  defp privacy(c, fields) do
    call(
      c.conn,
      "kitsulan.settings.v1.SettingsService",
      "SetUserSettings",
      struct!(Kitsulan.Settings.V1.SetUserSettingsRequest, fields),
      token: c.user
    )
  end

  defp restrict(c, ids),
    do: privacy(c, restricted_guilds: %Kitsulan.Settings.V1.RestrictedGuilds{guild_ids: ids})

  test "источники заявок задаёт получатель, запрет не отменяет встречное согласие", c do
    {phone, _, _} = sync(c.port, c.user)
    assert {:error, "invalid_argument", _, _} = privacy(c, friend_source_flags: 8)
    assert {:ok, _} = privacy(c, friend_source_flags: 0)
    assert {_, _, %{settings: %{friend_source_flags: 0}}} = event(phone, :user_settings_updated)
    assert {:error, "not_found", _, _} = change(c, c.owner, c.user_id, :request)
    assert {:ok, _} = privacy(c, friend_source_flags: 1)
    assert {:error, "not_found", _, _} = change(c, c.owner, c.user_id, :request)
    assert {:ok, _} = change(c, c.user, c.owner_id, :request)
    assert {:ok, _} = change(c, c.owner, c.user_id, :request)
    assert Friends.friends?(c.user_id, c.owner_id)
    wolf = register_wolf(c.conn, c)

    assert {:ok, _} =
             call(
               c.conn,
               "kitsulan.guild.v1.GuildService",
               "LeaveGuild",
               %G.LeaveGuildRequest{guild_id: c.guild_id},
               token: wolf.session.token
             )

    assert {:error, "not_found", _, _} = change(c, wolf.session.token, c.user_id, :request)
    assert {:ok, _} = privacy(c, friend_source_flags: 4)
    assert {:ok, _} = change(c, wolf.session.token, c.user_id, :request)
    assert {:ok, _} = block(c.conn, c.user, wolf.user.user_id, true)
    assert {:error, "not_found", _, _} = change(c, wolf.session.token, c.user_id, :request)
  end

  test "закрыты только входящие ЛС и звонки, друзья по-прежнему могут писать", c do
    assert {:ok, %{channel: %{channel_id: ch}}} = open(c.conn, c.owner, c.user_id)
    assert {:error, "invalid_argument", _, _} = restrict(c, [0])
    assert {:ok, _} = restrict(c, [c.guild_id])
    assert {:error, "permission_denied", _, _} = dm(c.conn, c.owner, ch, "нет")
    assert {:ok, _} = dm(c.conn, c.user, ch, "исходящее")
    assert {:error, _} = Kitsulan.Direct.ring(ch, c.owner_id)
    assert {:ok, _} = Kitsulan.Direct.ring(ch, c.user_id)
    {:ok, state} = Kitsulan.Direct.State.load(ch)
    refute Kitsulan.Direct.Voice.admits?(state, c.owner_id, ch)

    assert Kitsulan.Direct.Voice.admits?(
             %{
               state
               | call: %Kitsulan.Direct.Call{ringing: %{c.owner_id => {make_ref(), make_ref()}}}
             },
             c.owner_id,
             ch
           )

    assert {:ok, _} = Kitsulan.Direct.stop_ringing(ch, c.owner_id, [])
    assert {:ok, _} = change(c, c.owner, c.user_id, :request)
    assert {:ok, _} = change(c, c.user, c.owner_id, :accept)
    assert {:ok, _} = dm(c.conn, c.owner, ch, "друг")
    assert {:ok, _} = change(c, c.user, c.owner_id, :remove)
    assert {:ok, _} = restrict(c, [])
    assert {:ok, _} = dm(c.conn, c.owner, ch, "можно")
  end

  test "умолчание только для новых сообществ, достаточно одного общего с разрешением", c do
    assert {:ok, _} = privacy(c, default_guilds_restricted: true)
    assert Kitsulan.Direct.deliverable?(c.owner_id, c.user_id)

    assert {:ok, g} =
             Kitsulan.Guilds.create_guild(c.owner_id, %{
               name: "Вторая",
               icon_blake3: nil,
               initial_channels: []
             })

    assert {:ok, %{code: code}} = Kitsulan.Guilds.create_invite(g.id, c.owner_id, 0, 0, 0)
    {phone, _, _} = sync(c.port, c.user)
    assert {:ok, _} = Kitsulan.Guilds.join_by_invite(c.user_id, code)

    assert {_, _, %{settings: %{restricted_guilds: %{guild_ids: [id]}}}} =
             event(phone, :user_settings_updated)

    assert id == g.id
    assert Kitsulan.Direct.deliverable?(c.owner_id, c.user_id)
    assert {:ok, _} = restrict(c, [c.guild_id, g.id])
    refute Kitsulan.Direct.deliverable?(c.owner_id, c.user_id)
    assert {:ok, _} = privacy(c, default_guilds_restricted: false)
    refute Kitsulan.Direct.deliverable?(c.owner_id, c.user_id)

    # При повторном вступлении берём текущее умолчание, а прежнее ограничение
    # для первой гильдии сохраняется.
    assert {:ok, true} = Kitsulan.Guilds.leave_guild(g.id, c.user_id, 0)
    assert {:ok, _} = Kitsulan.Guilds.join_by_invite(c.user_id, code)
    assert Kitsulan.Direct.deliverable?(c.owner_id, c.user_id)
    {_, ready, _} = sync(c.port, c.user)
    assert ready.user_settings.restricted_guilds.guild_ids == [c.guild_id]
    assert ready.user_settings.default_guilds_restricted == false
  end
end
