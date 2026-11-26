defmodule KitsulanWeb.DirectTest do
  @moduledoc "Ш4б: личные каналы 1:1 (Р25, Р50–Р52) и блокировка в них."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages
  alias Kitsulan.Relationship.V1, as: R
  alias Kitsulan.Settings.V1, as: S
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
      guild_id: 0,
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

  # Третий — без общей гильдии: вступил по инвайту и вышел.
  defp stranger(conn, ctx) do
    invite = %G.CreateInviteRequest{guild_id: ctx.guild_id}

    {:ok, %{invite: %{code: code}}} =
      call(conn, "kitsulan.guild.v1.GuildService", "CreateInvite", invite, token: ctx.owner)

    register = %Id.RegisterRequest{
      username: "wolf",
      password: "пароль-волка",
      instance_invite: code
    }

    {:ok, wolf} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)
    leave = %G.LeaveGuildRequest{guild_id: ctx.guild_id}

    {:ok, _} =
      call(conn, "kitsulan.guild.v1.GuildService", "LeaveGuild", leave, token: wolf.session.token)

    wolf
  end

  test "открыть канал; собеседник видит его с первого сообщения; Ready несёт канал и непрочитанное",
       %{conn: conn, port: port} = ctx do
    {desk, _, _} = identify(port, ctx.owner)
    {fox, _, _} = identify(port, ctx.user)

    {:ok, opened} = open(conn, ctx.owner, ctx.user_id)

    assert {opened.channel.peer_id, opened.channel.can_send, opened.peer.username} ==
             {ctx.user_id, true, "fox"}

    channel_id = opened.channel.channel_id

    # Другим устройствам открывшего — сразу; собеседнику — пока ничего.
    {_desk, _seq, %{channel: %{channel_id: ^channel_id}}} = event(desk, :direct_channel_created)
    {fox, nil, :timeout} = event(fox, :direct_channel_created, 300)

    {:ok, again} = open(conn, ctx.owner, ctx.user_id)
    assert again.channel.channel_id == channel_id

    {:ok, _} = dm(conn, ctx.owner, channel_id, "привет, лиса")
    {fox, seq1, created} = event(fox, :direct_channel_created)
    {_fox, seq2, %{message: message}} = event(fox, :message_created)

    assert seq2 > seq1 and created.peer.username == "owner" and
             created.channel.peer_id == ctx.owner_id

    assert {message.guild_id, message.content} == {0, "привет, лиса"}

    {:ok, _} = dm(conn, ctx.owner, channel_id, "ещё")
    {_phone, ready, _} = identify(port, ctx.user)
    assert [%{channel_id: ^channel_id, can_send: true}] = ready.direct_channels
    assert [%{channel_id: ^channel_id, guild_id: 0, pts: 2}] = ready.direct_channel_states
    assert "owner" in Enum.map(ready.users, & &1.username)

    # Каждое непрочитанное сообщение собеседника — упоминание (Р51).
    assert %{unread_count: 2, mention_count: 2} =
             Enum.find(ready.read_states, &(&1.channel_id == channel_id))
  end

  test "без общей гильдии — NOT_FOUND, себе — INVALID_ARGUMENT", %{conn: conn} = ctx do
    wolf = stranger(conn, ctx)
    assert {:error, "not_found", _, _} = open(conn, ctx.owner, wolf.user.user_id)
    assert {:error, "not_found", _, _} = open(conn, ctx.owner, 4_242_424_242)
    assert {:error, "invalid_argument", _, _} = open(conn, ctx.owner, ctx.owner_id)
  end

  test "блокировка: заблокированный получает «не доставлено» и о ней не узнаёт",
       %{conn: conn, port: port} = ctx do
    {:ok, %{channel: %{channel_id: channel_id}}} = open(conn, ctx.owner, ctx.user_id)
    {:ok, _} = dm(conn, ctx.owner, channel_id, "привет")

    {owner, _, _} = identify(port, ctx.owner)
    {fox, _, _} = identify(port, ctx.user)

    {:ok, _} = block(conn, ctx.user, ctx.owner_id, true)
    {fox, _, %{blocked: true}} = event(fox, :block_updated)
    {fox, _, %{channel: %{can_send: false}}} = event(fox, :direct_channel_updated)

    assert {:error, "permission_denied", %{message: text}, _} =
             dm(conn, ctx.owner, channel_id, "ты тут?")

    assert text =~ "не доставлено"
    assert {:error, "permission_denied", _, _} = dm(conn, ctx.user, channel_id, "и я не могу")

    # «Печатает…» через блокировку не проходит.
    owner = send_kind(owner, :start_typing, %GW.StartTyping{guild_id: 0, channel_id: channel_id})
    assert {_fox, :timeout} = next_ephemeral(fox, :typing_started, 300)

    # Заблокированный ничего не узнал: ни блокировки, ни смены can_send.
    {owner, nil, :timeout} = event(owner, :block_updated, 300)
    {_owner, nil, :timeout} = event(owner, :direct_channel_updated, 300)

    {:ok, _} = block(conn, ctx.user, ctx.owner_id, false)
    {:ok, _} = dm(conn, ctx.owner, channel_id, "снова можно")
  end

  test "общей гильдии не осталось — писать нельзя, историю читать можно",
       %{conn: conn, port: port} = ctx do
    {:ok, %{channel: %{channel_id: channel_id}}} = open(conn, ctx.owner, ctx.user_id)
    {:ok, _} = dm(conn, ctx.owner, channel_id, "до выхода")
    {owner, _, _} = identify(port, ctx.owner)

    leave = %G.LeaveGuildRequest{guild_id: ctx.guild_id}
    {:ok, _} = call(conn, "kitsulan.guild.v1.GuildService", "LeaveGuild", leave, token: ctx.user)
    {_owner, _, %{channel: %{can_send: false}}} = event(owner, :direct_channel_updated)

    assert {:error, "permission_denied", _, _} = dm(conn, ctx.owner, channel_id, "после")

    history = %M.GetHistoryRequest{guild_id: 0, channel_id: channel_id}

    {:ok, %{messages: [%{content: "до выхода"}]}} =
      call(conn, @messages, "GetHistory", history, token: ctx.user)

    # Канал уже есть — открывается, но с can_send: false (Р50).
    {:ok, %{channel: %{can_send: false}}} = open(conn, ctx.user, ctx.owner_id)
  end

  test "правка, удаление, версии и догонка — только своё и только участникам",
       %{conn: conn, port: port} = ctx do
    {:ok, %{channel: %{channel_id: channel_id}}} = open(conn, ctx.owner, ctx.user_id)
    {:ok, sent} = dm(conn, ctx.owner, channel_id, "черновик")
    id = sent.message.message_id
    {fox, _, _} = identify(port, ctx.user)

    edit = fn token, content ->
      request = %M.EditMessageRequest{
        guild_id: 0,
        channel_id: channel_id,
        message_id: id,
        content: content
      }

      call(conn, @messages, "EditMessage", request, token: token)
    end

    {:ok, %{applied: true}} = edit.(ctx.owner, "чистовик")
    {fox, _, %{message: %{content: "чистовик"}}} = event(fox, :message_updated)
    assert {:error, "permission_denied", _, _} = edit.(ctx.user, "моё")

    revisions = %M.GetMessageRevisionsRequest{guild_id: 0, channel_id: channel_id, message_id: id}

    {:ok, %{revisions: [%{content: "черновик"}]}} =
      call(conn, @messages, "GetMessageRevisions", revisions, token: ctx.user)

    changes = %M.GetChannelChangesRequest{guild_id: 0, channel_id: channel_id, since_pts: 0}

    {:ok, %{result: {:changes, %{pts: 2}}}} =
      call(conn, @messages, "GetChannelChanges", changes, token: ctx.user)

    wolf = stranger(conn, ctx)

    assert {:error, "not_found", _, _} =
             call(conn, @messages, "GetChannelChanges", changes, token: wolf.session.token)

    delete = fn token ->
      request = %M.DeleteMessagesRequest{guild_id: 0, channel_id: channel_id, message_ids: [id]}
      call(conn, @messages, "DeleteMessages", request, token: token)
    end

    assert {:error, "permission_denied", _, _} = delete.(ctx.user)
    {:ok, _} = delete.(ctx.owner)
    {_fox, _, %{message_ids: [^id]}} = event(fox, :messages_deleted)
  end

  test "прочитанное, уведомления канала (Р52) и «печатает…»", %{conn: conn, port: port} = ctx do
    {:ok, %{channel: %{channel_id: channel_id}}} = open(conn, ctx.owner, ctx.user_id)
    {:ok, first} = dm(conn, ctx.owner, channel_id, "раз")
    {:ok, _} = dm(conn, ctx.owner, channel_id, "два")
    {fox, _, _} = identify(port, ctx.user)

    {:ok, view} = Messages.read_state(0, ctx.user_id, channel_id)
    assert {view.unread_count, view.mention_count} == {2, 2}

    ack = %M.AckReadRequest{
      guild_id: 0,
      channel_id: channel_id,
      message_id: first.message.message_id
    }

    {:ok, %{read_state: %{unread_count: 1, mention_count: 1}}} =
      call(conn, @messages, "AckRead", ack, token: ctx.user)

    mute = %S.SetNotificationSettingsRequest{guild_id: 0, channel_id: channel_id, muted: true}

    {:ok, %{applied: true, settings: s}} =
      call(conn, "kitsulan.settings.v1.SettingsService", "SetNotificationSettings", mute,
        token: ctx.user
      )

    assert {s.guild_id, s.channel_id, s.muted} == {0, channel_id, true}
    {fox, _, %{settings: %{muted: true}}} = event(fox, :notification_settings_updated)

    bad = %{mute | suppress_everyone: true}

    assert {:error, "invalid_argument", _, _} =
             call(conn, "kitsulan.settings.v1.SettingsService", "SetNotificationSettings", bad,
               token: ctx.user
             )

    {_phone, ready, _} = identify(port, ctx.user)
    assert [%{guild_id: 0, muted: true}] = ready.notification_settings

    {owner, _, _} = identify(port, ctx.owner)
    _owner = send_kind(owner, :start_typing, %GW.StartTyping{guild_id: 0, channel_id: channel_id})
    {_fox, typing} = next_ephemeral(fox, :typing_started)
    assert {typing.guild_id, typing.channel_id, typing.user_id} == {0, channel_id, ctx.owner_id}
  end
end
