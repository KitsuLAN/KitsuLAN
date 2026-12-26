defmodule KitsulanWeb.FriendsTest do
  @moduledoc "Р386: друзья и заявки."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Direct.Privacy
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

  defp group_change(c, token, id, action) do
    call(
      c.conn,
      "kitsulan.direct.v1.DirectService",
      "ChangeDirectGroup",
      %D.ChangeDirectGroupRequest{channel_id: id, change: action},
      token: token
    )
  end

  test "сообщения группы, отзыв на двух устройствах и граница при возвращении", c do
    wolf = register_wolf(c.conn, c)
    wid = wolf.user.user_id
    wt = wolf.session.token

    create = fn ->
      call(
        c.conn,
        "kitsulan.direct.v1.DirectService",
        "CreateDirectGroup",
        %D.CreateDirectGroupRequest{user_ids: [c.user_id, wid]},
        token: c.owner
      )
    end

    assert {:error, "permission_denied", _, _} = create.()

    for {uid, t} <- [{c.user_id, c.user}, {wid, wt}] do
      assert {:ok, _} = change(c, c.owner, uid, :request)
      assert {:ok, _} = change(c, t, c.owner_id, :accept)
    end

    {:ok, %{group: %{channel_id: id}}} = create.()
    {desk, old_session, _} = sync(c.port, c.user)
    {phone, _, _} = sync(c.port, c.user)

    history = fn ->
      call(c.conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: id}, token: c.user)
    end

    reply = fn token, target ->
      call(
        c.conn,
        @messages,
        "SendMessage",
        %M.SendMessageRequest{channel_id: id, content: "ответ", reply_to_id: target},
        token: token
      )
    end

    add = {:add_users, %D.GroupRecipients{user_ids: [c.user_id]}}

    assert {:ok, %{message: %{message_id: old, mention_user_ids: [^wid]}}} =
             dm(c.conn, c.owner, id, "архив <@#{wid}> <@123>")

    search = fn ->
      call(
        c.conn,
        @messages,
        "SearchMessages",
        %M.SearchMessagesRequest{channel_ids: [id], text: "архив"},
        token: c.user
      )
    end

    react = fn ->
      call(
        c.conn,
        @messages,
        "AddReaction",
        %M.AddReactionRequest{channel_id: id, message_id: old, emoji: "👍"},
        token: c.user
      )
    end

    assert {:ok, %{messages: [_]}} = search.()
    assert {:ok, _} = react.()

    for device <- [desk, phone] do
      assert {_, _, %{message: %{message_id: ^old}}} = event(device, :message_created)
    end

    assert {:ok, %{messages: [_]}} = history.()

    assert {:ok, %{mention_count: 1, unread_count: 1}} =
             Kitsulan.Messages.read_state(0, c.user_id, id)

    assert {:ok, _} = group_change(c, c.owner, id, {:remove_user, c.user_id})
    assert {:error, "not_found", _, _} = history.()
    assert {:error, "not_found", _, _} = dm(c.conn, c.user, id, "нет")
    assert {:ok, _} = dm(c.conn, wt, id, "между")

    for device <- [desk, phone] do
      assert {_, nil, :timeout} = event(device, :message_created, 150)
    end

    assert {:ok, _} = group_change(c, c.owner, id, add)
    assert {:ok, %{messages: []}} = history.()

    assert {:ok, %{mention_count: 0, unread_count: 0}} =
             Kitsulan.Messages.read_state(0, c.user_id, id)

    assert {:error, "not_found", _, _} = reply.(c.user, old)
    assert {:error, "not_found", _, _} = react.()
    assert {:ok, %{messages: []}} = search.()
    assert {:error, _} = Kitsulan.Messages.History.authorize(0, c.user_id, id, old)

    assert {:ok, [{:ok, {0, %{messages: [], state: %{last_message_id: 0}}}}]} =
             Kitsulan.Messages.histories(c.user_id, [{id, nil, 1}])

    assert {:ok, _} = reply.(c.owner, old)
    assert {:ok, %{messages: [msg]}} = history.()
    assert msg.content == "ответ"
    assert msg.reply_to == nil

    assert {:ok, {:changes, %{messages: [%{reply_to_id: nil}], replies: replies}}} =
             Kitsulan.Messages.changes(0, c.user_id, id, 0, 50, 100)

    assert replies == %{}

    for device <- [desk, phone] do
      assert {_, _, %{message: %{reply_to: nil, content: "ответ"}}} =
               event(device, :message_created)
    end

    # Продолжение с позиции до исключения не должно повторно выдать старую цитату.
    Client.close(desk)
    {late, _} = Client.recv(Client.connect(c.port))
    resume = %GW.Resume{token: c.user, session_id: old_session.session_id, last_seq: 0}
    late = Client.send_frame(late, %GW.ClientFrame{kind: {:resume, resume}})
    assert {_, %GW.ServerFrame{kind: {:invalid_session, %{resumable: false}}}} = Client.recv(late)
    {_, ready, _} = sync(c.port, c.user)

    assert Enum.any?(
             ready.channel_states,
             &(&1.channel_id == id and &1.last_message_id == msg.message_id)
           )

    assert Enum.any?(ready.read_states, &(&1.channel_id == id and &1.mention_count == 1))
    assert {:ok, _} = Kitsulan.Messages.ack_read(0, c.user_id, id, msg.message_id)

    assert {:ok, _} =
             group_change(c, c.owner, id, {:settings, %D.GroupSettings{full_history: true}})

    assert {:ok, %{messages: [_]}} = history.()
    assert {:ok, _} = group_change(c, c.owner, id, {:remove_user, c.user_id})
    assert {:ok, _} = group_change(c, c.owner, id, add)
    assert {:ok, %{messages: [_, _, _]}} = history.()
    assert {:ok, _} = block(c.conn, c.user, wid, true)
    assert {:ok, _} = dm(c.conn, wt, id, "группа остаётся")
    assert {:ok, %{mention_count: 0}} = Kitsulan.Messages.read_state(0, c.user_id, id)
    assert {:ok, _} = dm(c.conn, c.user, id, "ответ группе")
  end

  test "группа на двух устройствах, граница истории, выход, повторное вступление и передача", c do
    wolf = register_wolf(c.conn, c)
    wid = wolf.user.user_id
    wt = wolf.session.token

    create = fn ->
      call(
        c.conn,
        "kitsulan.direct.v1.DirectService",
        "CreateDirectGroup",
        %D.CreateDirectGroupRequest{user_ids: [c.user_id, wid]},
        token: c.owner
      )
    end

    assert {:error, "permission_denied", _, _} = create.()

    for {uid, t} <- [{c.user_id, c.user}, {wid, wt}] do
      assert {:ok, _} = change(c, c.owner, uid, :request)
      assert {:ok, _} = change(c, t, c.owner_id, :accept)
    end

    {desk, _, _} = sync(c.port, c.owner)
    {phone, _, _} = sync(c.port, c.owner)
    {fox, _, _} = sync(c.port, c.user)
    assert {:ok, %{group: %{channel_id: id, full_history: false}}} = create.()

    for client <- [desk, phone] do
      assert {_, _, %{group: %{channel_id: ^id, members: [_, _, _]}}} =
               event(client, :direct_group_changed)
    end

    {fox, _, %{group: %{channel_id: ^id}}} = event(fox, :direct_group_changed)

    floor = fn uid ->
      Kitsulan.Repo.query!(
        "SELECT history_floor FROM direct_group_members WHERE channel_id=$1 AND user_id=$2",
        [id, uid]
      ).rows
    end

    assert [[initial]] = floor.(c.user_id)
    assert initial == 1
    assert {:error, "invalid_argument", _, _} = group_change(c, c.owner, id, {:transfer_owner, 0})
    assert {:error, "permission_denied", _, _} = group_change(c, c.user, id, {:remove_user, wid})
    icon = Base.decode64!("UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA")

    for bad <- ["<svg/>", :binary.copy("a", 8193)] do
      assert {:error, "invalid_argument", _, _} =
               group_change(c, c.owner, id, {:settings, %D.GroupSettings{icon_webp: bad}})
    end

    settings = {:settings, %D.GroupSettings{name: " Team ", full_history: true, icon_webp: icon}}
    assert {:error, "permission_denied", _, _} = group_change(c, c.user, id, settings)
    assert {:ok, %{group: %{name: "Team"}}} = group_change(c, c.owner, id, settings)

    {fox, _, %{group: %{full_history: true, icon_webp: ^icon}}} =
      event(fox, :direct_group_changed)

    assert [[^initial]] = floor.(c.user_id)
    assert {:ok, _} = group_change(c, c.owner, id, {:remove_user, c.user_id})
    assert {_, _, %{channel_id: ^id, group: nil}} = event(fox, :direct_group_changed)
    {_, ready, _} = sync(c.port, c.user)
    assert [] == ready.direct_groups
    assert {:error, "not_found", _, _} = group_change(c, c.user, id, settings)

    assert {:error, "invalid_argument", _, _} =
             group_change(
               c,
               c.owner,
               id,
               {:add_users, %D.GroupRecipients{user_ids: [c.user_id, wid]}}
             )

    assert [] == floor.(c.user_id)
    assert {:ok, _} = block(c.conn, c.user, wid, true)

    assert {:error, "permission_denied", _, _} =
             group_change(c, c.owner, id, {:add_users, %D.GroupRecipients{user_ids: [c.user_id]}})

    assert {:ok, _} = block(c.conn, c.user, wid, false)

    assert {:ok, _} =
             group_change(c, c.owner, id, {:add_users, %D.GroupRecipients{user_ids: [c.user_id]}})

    assert [[0]] == floor.(c.user_id)
    assert {:ok, %{group: nil}} = group_change(c, c.owner, id, {:leave, true})
    {_, ready, _} = sync(c.port, c.user)
    assert [%{owner_id: ^wid, full_history: true, icon_webp: ^icon}] = ready.direct_groups

    assert {:ok, %{group: %{icon_webp: "", name: "Team"}}} =
             group_change(c, wt, id, {:settings, %D.GroupSettings{icon_webp: ""}})

    assert {:ok, _} = group_change(c, wt, id, {:transfer_owner, c.user_id})
    assert {:ok, _} = group_change(c, c.user, id, {:remove_user, wid})
    assert {:ok, _} = group_change(c, c.user, id, {:leave, true})
    assert [] == Kitsulan.Repo.query!("SELECT id FROM direct_groups WHERE id=$1", [id]).rows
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

  test "друзья без общей гильдии видят изменения статуса до удаления дружбы", c do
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

    {owner, _, _} = sync(c.port, c.owner)
    {wolf, _, _} = sync(c.port, token)

    assert {owner, %{presence: %{user_id: ^id, status: :PRESENCE_STATUS_ONLINE}}} =
             next_ephemeral(owner, :presence_updated)

    wolf = send_kind(wolf, :update_presence, %GW.UpdatePresence{status: :PRESENCE_STATUS_IDLE})

    assert {owner, %{presence: %{user_id: ^id, status: :PRESENCE_STATUS_IDLE}}} =
             next_ephemeral(owner, :presence_updated)

    assert {:ok, _} = change(c, c.owner, id, :remove)
    {owner, _, %{user_id: ^id}} = event(owner, :friendship_updated)
    _wolf = send_kind(wolf, :update_presence, %GW.UpdatePresence{status: :PRESENCE_STATUS_ONLINE})
    assert {_, :timeout} = next_ephemeral(owner, :presence_updated, 300)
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

  test "голосовая активность — наследование, исключение и сброс на всех устройствах", c do
    hide = {:share_voice_activity, false}
    assert {:error, "not_found", _, _} = change(c, c.user, c.owner_id, hide)
    assert {:ok, _} = change(c, c.owner, c.user_id, :request)
    assert {:error, "not_found", _, _} = change(c, c.user, c.owner_id, hide)
    assert {:ok, _} = change(c, c.user, c.owner_id, :accept)
    {friend, ready, _} = sync(c.port, c.owner)
    assert [%{friend_shares_voice_activity: true, share_voice_activity: nil}] = ready.friendships
    {phone, _, _} = sync(c.port, c.user)
    assert {:ok, _} = privacy(c, default_share_voice_activity: false)

    assert {friend, _, %{friend_shares_voice_activity: false}} =
             event(friend, :friendship_updated)

    assert {:ok, _} = change(c, c.user, c.owner_id, {:share_voice_activity, true})
    assert {phone, _, %{share_voice_activity: true}} = event(phone, :friendship_updated)

    assert {friend, _, %{friend_shares_voice_activity: true, share_voice_activity: nil}} =
             event(friend, :friendship_updated)

    assert {:ok, _} = privacy(c, default_share_voice_activity: true)
    assert {:ok, _} = privacy(c, default_share_voice_activity: false)
    {_, snapshot, _} = sync(c.port, c.owner)
    assert [%{friend_shares_voice_activity: true}] = snapshot.friendships
    assert {:ok, _} = change(c, c.user, c.owner_id, :inherit_voice_activity)
    assert {_, _, %{share_voice_activity: nil}} = event(phone, :friendship_updated)
    assert {_, _, %{friend_shares_voice_activity: false}} = event(friend, :friendship_updated)
    assert {:ok, _} = change(c, c.user, c.owner_id, hide)
    assert {:ok, _} = privacy(c, default_share_voice_activity: true)
    refute Friends.get(c.owner_id, c.user_id).friend_shares_voice_activity
    assert Friends.get(c.user_id, c.owner_id).friend_shares_voice_activity
    assert {:ok, _} = block(c.conn, c.user, c.owner_id, true)
    assert {:error, "not_found", _, _} = change(c, c.user, c.owner_id, hide)
    assert Friends.list(c.owner_id) == []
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

  defp check_call(c, token, ch) do
    call(
      c.conn,
      "kitsulan.direct.v1.DirectService",
      "CheckDirectCall",
      %D.CheckDirectCallRequest{channel_id: ch},
      token: token
    )
  end

  test "аудитории независимы, синхронизируются и не дают обойти запрет через голос", c do
    {phone, _, _} = sync(c.port, c.user)
    assert {:ok, %{channel: %{channel_id: ch}}} = open(c.conn, c.owner, c.user_id)
    assert {:ok, %{ringable: true}} = check_call(c, c.owner, ch)
    refute Privacy.can_add_to_group?(c.owner_id, c.user_id)
    assert {:ok, _} = privacy(c, incoming_call_flags: 40, group_dm_add_permission_flags: 4)

    assert {_, _, %{settings: %{incoming_call_flags: 40, group_dm_add_permission_flags: 4}}} =
             event(phone, :user_settings_updated)

    assert Privacy.can_add_to_group?(c.owner_id, c.user_id)
    assert {:ok, %{ringable: false}} = check_call(c, c.owner, ch)
    assert {:error, _} = Kitsulan.Direct.ring(ch, c.owner_id)
    {:ok, state} = Kitsulan.Direct.State.load(ch)
    refute Kitsulan.Direct.Voice.admits?(state, c.owner_id, ch)
    assert {:ok, _} = dm(c.conn, c.owner, ch, "сообщение")
    assert {:ok, _} = change(c, c.owner, c.user_id, :request)
    assert {:ok, _} = change(c, c.user, c.owner_id, :accept)
    assert {:ok, %{ringable: true}} = check_call(c, c.owner, ch)
    assert {:ok, _} = privacy(c, incoming_call_flags: 16, group_dm_add_permission_flags: 16)
    refute Privacy.can_call?(c.owner_id, c.user_id)
    refute Privacy.can_add_to_group?(c.owner_id, c.user_id)
    assert {:ok, _} = privacy(c, group_dm_add_permission_flags: 8)
    assert Privacy.can_add_to_group?(c.owner_id, c.user_id)
  end

  test "неоднозначные сочетания флагов отклоняются", c do
    for flags <- [0, 5, 12, 24, 32, 48, 64] do
      assert {:error, "invalid_argument", _, _} = privacy(c, incoming_call_flags: flags)
    end

    for flags <- [0, 6, 36] do
      assert {:error, "invalid_argument", _, _} = privacy(c, group_dm_add_permission_flags: flags)
    end
  end

  test "добавление в группу учитывает блокировки с каждым участником", c do
    alias Kitsulan.Direct.GroupPolicy
    wolf = register_wolf(c.conn, c)
    id = wolf.user.user_id
    assert {:ok, _} = change(c, c.owner, id, :request)
    assert {:ok, _} = change(c, wolf.session.token, c.owner_id, :accept)
    assert {:ok, _} = privacy(c, group_dm_add_permission_flags: 4)
    members = [c.owner_id, id]
    assert :ok = GroupPolicy.add(c.owner_id, members, [c.user_id])
    assert :ok = GroupPolicy.create(c.owner_id, [c.user_id, id])
    assert {:ok, _} = block(c.conn, c.user, id, true)
    assert {:error, :denied} = GroupPolicy.add(c.owner_id, members, [c.user_id])
    assert {:error, :denied} = GroupPolicy.add(c.owner_id, [c.owner_id, c.user_id], [id])
    assert {:error, :denied} = GroupPolicy.create(c.owner_id, [c.user_id, id])
  end

  test "звонок без общей гильдии не даёт прав на сообщения и группы", c do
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

    assert {:error, "not_found", _, _} = open(c.conn, token, c.user_id)
    assert {:ok, _} = privacy(c, incoming_call_flags: 1, group_dm_add_permission_flags: 4)
    refute Privacy.can_call?(id, c.user_id)
    assert {:ok, _} = change(c, c.user, c.owner_id, :request)
    assert {:ok, _} = change(c, c.owner, c.user_id, :accept)
    assert {:ok, %{channel: %{channel_id: ch, can_send: false}}} = open(c.conn, token, c.user_id)
    assert {:error, "not_found", _, _} = check_call(c, c.owner, ch)
    assert {:ok, %{ringable: true}} = check_call(c, token, ch)
    assert {:ok, _} = Kitsulan.Direct.ring(ch, id)
    assert {:ok, _} = Kitsulan.Direct.stop_ringing(ch, id, [])
    assert {:error, _, _, _} = dm(c.conn, token, ch, "нет")
    refute Privacy.can_add_to_group?(id, c.user_id)
    assert {:ok, _} = change(c, c.user, c.owner_id, :remove)
    refute Privacy.can_call?(id, c.user_id)
    assert {:ok, _} = privacy(c, incoming_call_flags: 36)
    assert Privacy.can_call?(id, c.user_id)
    assert {:ok, _} = block(c.conn, c.user, id, true)
    refute Privacy.can_call?(id, c.user_id)
    assert {:error, _} = Kitsulan.Direct.ring(ch, id)
  end

  test "запрет ЛС в общем сообществе не отменяет независимые источники звонков", c do
    wolf = register_wolf(c.conn, c)

    for {token, id} <- [{c.user, c.user_id}, {c.owner, c.owner_id}] do
      assert {:ok, _} = change(c, token, wolf.user.user_id, :request)
      assert {:ok, _} = change(c, wolf.session.token, id, :accept)
    end

    assert {:ok, _} = restrict(c, [c.guild_id])
    refute Privacy.can_call?(c.owner_id, c.user_id)

    for flags <- [1, 3, 4, 33, 35, 36] do
      assert {:ok, _} = privacy(c, incoming_call_flags: flags, group_dm_add_permission_flags: 4)
      assert Privacy.can_call?(c.owner_id, c.user_id)
      refute Privacy.can_add_to_group?(c.owner_id, c.user_id)
    end

    assert {:ok, _} = block(c.conn, c.owner, c.user_id, true)
    refute Privacy.can_call?(c.owner_id, c.user_id)
    refute Privacy.can_call?(c.user_id, c.owner_id)
  end

  defp profile(c, token) do
    call(
      c.conn,
      "kitsulan.identity.v1.IdentityService",
      "GetUserProfile",
      %Id.GetUserProfileRequest{user_id: c.user_id, guild_id: c.guild_id},
      token: token
    )
  end

  test "аудитория профиля меняется при 201-м участнике и синхронизируется", c do
    {observer, _, _} = sync(c.port, c.owner)
    {phone, _, _} = sync(c.port, c.user)
    assert {:error, "invalid_argument", _, _} = privacy(c, profile_privacy: 3)

    Kitsulan.Repo.query!("""
    INSERT INTO users (id, username, inserted_at, updated_at)
    SELECT i, 'audience' || i, now(), now() FROM generate_series(720001, 720199) i
    """)

    Kitsulan.Repo.query!(
      """
      INSERT INTO members (guild_id, user_id, joined_at, joined_id)
      SELECT $1, i, now(), i FROM generate_series(720001, 720198) i
      """,
      [c.guild_id]
    )

    assert %{rows: [[200]]} =
             Kitsulan.Repo.query!("SELECT count(*) FROM members WHERE guild_id=$1", [c.guild_id])

    assert {:ok, %{profile_limited: false, about: %Id.ProfileAbout{}}} = profile(c, c.owner)

    Kitsulan.Repo.query!(
      "INSERT INTO members (guild_id,user_id,joined_at,joined_id) VALUES ($1,720199,now(),720199)",
      [c.guild_id]
    )

    gid = c.guild_id

    assert {:ok, %{profile_limited: true, about: nil, mutual_guilds: [%{guild_id: ^gid}]}} =
             profile(c, c.owner)

    assert {:ok, _} = privacy(c, profile_privacy: 0)
    assert {_, _, %{settings: %{profile_privacy: 0}}} = event(phone, :user_settings_updated)
    uid = c.user_id
    assert {_, _, %{user_id: ^uid}} = event(observer, :profile_invalidated)
    assert {:ok, %{profile_limited: false}} = profile(c, c.owner)
    assert {:ok, _} = privacy(c, profile_privacy: 1)
    assert {:ok, %{profile_limited: true}} = profile(c, c.owner)
    Kitsulan.Repo.query!("DELETE FROM members WHERE guild_id=$1 AND user_id=720199", [c.guild_id])
    assert {:ok, %{profile_limited: false}} = profile(c, c.owner)
  end

  test "заявка и старый диалог не заменяют дружбу, блокировка действует в обе стороны", c do
    assert {:ok, _} = open(c.conn, c.owner, c.user_id)
    assert {:ok, _} = privacy(c, profile_privacy: 2)
    assert {:ok, %{profile_limited: false}} = profile(c, c.user)
    assert {:ok, _} = change(c, c.owner, c.user_id, :request)
    assert {:ok, %{profile_limited: true}} = profile(c, c.owner)
    assert {:ok, _} = change(c, c.user, c.owner_id, :accept)
    assert {:ok, %{profile_limited: false}} = profile(c, c.owner)
    assert {:ok, _} = privacy(c, profile_privacy: 0)
    assert {:ok, _} = block(c.conn, c.user, c.owner_id, true)
    assert {:ok, %{profile_limited: true}} = profile(c, c.owner)
    refute Kitsulan.Profiles.full?(c.user_id, c.owner_id)
    assert {:ok, _} = block(c.conn, c.user, c.owner_id, false)
    assert {:ok, %{profile_limited: false}} = profile(c, c.owner)

    assert {:ok, _} =
             call(
               c.conn,
               "kitsulan.guild.v1.GuildService",
               "LeaveGuild",
               %G.LeaveGuildRequest{guild_id: c.guild_id},
               token: c.user
             )

    assert {:ok, %{profile_limited: true, guild_profile: nil, mutual_guilds: []}} =
             profile(c, c.owner)
  end
end
