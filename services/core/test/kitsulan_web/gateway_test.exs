defmodule KitsulanWeb.GatewayTest do
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Message.V1, as: M
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # --- Тесты ---

  test "Hello, Sync и Synced: только видимые каналы", %{port: port} = ctx do
    {client, synced, hello} = sync(port, ctx.user)

    assert hello.min_protocol_version == 1 and hello.heartbeat_interval_ms > 0
    assert synced.user.username == "fox"
    assert byte_size(synced.session_id) == 16
    assert synced.account_version > 0

    assert [guild] = synced.guilds
    assert Enum.map(guild.structure.channels, & &1.name) == ["общий"]
    assert guild.version > 0 and guild.self_member.user_id == ctx.user_id

    assert MapSet.new(synced.channel_states, &{&1.channel_id, &1.guild_id}) ==
             MapSet.new([{ctx.public, ctx.guild_id}, {ctx.user_id, 0}])

    assert guild.member_count == 2

    assert MapSet.new(synced.read_states, &{&1.channel_id, &1.unread_count}) ==
             MapSet.new([{ctx.public, 0}, {ctx.user_id, 0}])

    Client.close(client)
  end

  test "чат голосового канала (Р353): голова и непрочитанное в Synced",
       %{conn: conn, port: port} = ctx do
    {:ok, %{channel: voice}} =
      call(
        conn,
        @guilds,
        "CreateChannel",
        %G.CreateChannelRequest{guild_id: ctx.guild_id, kind: :CHANNEL_KIND_VOICE, name: "голос"},
        token: ctx.owner
      )

    {:ok, %{message: sent}} =
      call(
        conn,
        @messages,
        "SendMessage",
        %M.SendMessageRequest{channel_id: voice.channel_id, content: "кто в голосе?"},
        token: ctx.owner
      )

    {client, synced, _} = sync(port, ctx.user)

    assert %{last_message_id: last} =
             Enum.find(synced.channel_states, &(&1.channel_id == voice.channel_id))

    assert last == sent.message_id

    assert %{unread_count: 1} =
             Enum.find(synced.read_states, &(&1.channel_id == voice.channel_id))

    Client.close(client)
  end

  test "Sync с версиями: неизменное не приходит, головы каналов — всегда",
       %{port: port} = ctx do
    {client, first, _} = sync(port, ctx.user)
    Client.close(client)
    [guild] = first.guilds

    known = %{account_version: first.account_version, guilds: [{guild.guild_id, guild.version}]}
    {client, again, _} = sync(port, ctx.user, :PRESENCE_STATUS_UNSPECIFIED, known)

    assert [%{structure: nil, self_member: %{user_id: user_id}}] = again.guilds
    assert user_id == ctx.user_id
    assert {again.user_settings, again.notification_settings, again.blocks} == {nil, [], []}
    assert again.account_version == first.account_version
    assert again.channel_states == first.channel_states

    # Другая версия структуры — структура приходит снова.
    stale = %{known | guilds: [{guild.guild_id, guild.version - 1}]}
    {client2, third, _} = sync(port, ctx.user, :PRESENCE_STATUS_UNSPECIFIED, stale)
    assert [%{structure: %{channels: [_]}}] = third.guilds

    Client.close(client)
    Client.close(client2)
  end

  test "события другого клиента: seq подряд, тайное не приходит, nonce — автору",
       %{conn: conn, port: port} = ctx do
    {user, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    say(conn, ctx.owner, ctx.public, "привет", 777)
    say(conn, ctx.owner, ctx.secret, "секрет")
    say(conn, ctx.owner, ctx.public, "ещё")

    {user, %GW.ServerFrame{seq: 1, kind: {:event, %{kind: {:message_created, first}}}}} =
      next_event(user)

    {user, %GW.ServerFrame{seq: 2, kind: {:event, %{kind: {:message_created, second}}}}} =
      next_event(user)

    assert first.message.content == "привет" and first.message.nonce == 0
    assert [%{username: "owner"}] = first.users
    assert second.message.content == "ещё"
    assert second.pts == first.pts + 1

    # Тайный канал пользователю не виден — ничего больше не пришло.
    assert {_user, :timeout} = next_event(user, 300)

    {owner, %GW.ServerFrame{kind: {:event, %{kind: {:message_created, own}}}}} = next_event(owner)
    assert own.message.nonce == 777

    Client.close(owner)
  end

  test "разрыв и Resume без потерь", %{conn: conn, port: port} = ctx do
    {client, ready, _} = sync(port, ctx.user)

    say(conn, ctx.owner, ctx.public, "до разрыва")
    {client, %GW.ServerFrame{seq: 1}} = next_event(client)
    Client.close(client)

    say(conn, ctx.owner, ctx.public, "пока не было")
    say(conn, ctx.owner, ctx.public, "и это")

    client = Client.connect(port)
    {client, %GW.ServerFrame{kind: {:hello, _}}} = Client.recv(client)

    resume = %GW.Resume{token: ctx.user, session_id: ready.session_id, last_seq: 1}
    client = Client.send_frame(client, %GW.ClientFrame{kind: {:resume, resume}})

    {client, %GW.ServerFrame{kind: {:resumed, _}}} = Client.recv(client)

    {client, %GW.ServerFrame{seq: 2, kind: {:event, %{kind: {:message_created, a}}}}} =
      Client.recv(client)

    {client, %GW.ServerFrame{seq: 3, kind: {:event, %{kind: {:message_created, b}}}}} =
      Client.recv(client)

    assert {a.message.content, b.message.content} == {"пока не было", "и это"}
    Client.close(client)
  end

  # Р141: при смене сети клиент продолжает сессию по второму соединению, не закрыв первое.
  test "Resume по второму соединению при живом первом: сессия переезжает, первое молчит",
       %{conn: conn, port: port} = ctx do
    {first, ready, _} = sync(port, ctx.user)

    say(conn, ctx.owner, ctx.public, "до смены сети")
    {first, %GW.ServerFrame{seq: 1}} = next_event(first)

    second = Client.connect(port)
    {second, %GW.ServerFrame{kind: {:hello, _}}} = Client.recv(second)
    resume = %GW.Resume{token: ctx.user, session_id: ready.session_id, last_seq: 1}
    second = Client.send_frame(second, %GW.ClientFrame{kind: {:resume, resume}})
    {second, %GW.ServerFrame{kind: {:resumed, _}}} = Client.recv(second)

    say(conn, ctx.owner, ctx.public, "после смены сети")

    {second, %GW.ServerFrame{seq: 2, kind: {:event, %{kind: {:message_created, a}}}}} =
      next_event(second)

    assert a.message.content == "после смены сети"
    assert {first, :timeout} = next_event(first, 200)

    # Клиент закрывает старое уже после переезда — сессия живёт дальше.
    Client.close(first)
    say(conn, ctx.owner, ctx.public, "и дальше")
    {second, %GW.ServerFrame{seq: 3}} = next_event(second)
    Client.close(second)
  end

  test "Resume: чужая или истёкшая сессия — InvalidSession, лишний seq — 4005",
       %{port: port} = ctx do
    Application.put_env(:kitsulan, :gateway, resume_window_ms: 100)
    {client, ready, _} = sync(port, ctx.user)

    # seq больше выданного.
    bad_seq = Client.connect(port)
    {bad_seq, _hello} = Client.recv(bad_seq)
    resume = %GW.Resume{token: ctx.user, session_id: ready.session_id, last_seq: 99}
    bad_seq = Client.send_frame(bad_seq, %GW.ClientFrame{kind: {:resume, resume}})
    assert {_, {:closed, 4005}} = Client.recv(bad_seq)

    # Неизвестная сессия.
    unknown = Client.connect(port)
    {unknown, _hello} = Client.recv(unknown)
    resume = %GW.Resume{token: ctx.user, session_id: :crypto.strong_rand_bytes(16), last_seq: 0}
    unknown = Client.send_frame(unknown, %GW.ClientFrame{kind: {:resume, resume}})

    assert {_,
            %GW.ServerFrame{
              kind: {:invalid_session, %{resumable: false, identify_spread_ms: 5_000}}
            }} = Client.recv(unknown)

    # Окно продолжения истекло.
    Client.close(client)
    Process.sleep(300)

    late = Client.connect(port)
    {late, _hello} = Client.recv(late)
    resume = %GW.Resume{token: ctx.user, session_id: ready.session_id, last_seq: 0}
    late = Client.send_frame(late, %GW.ClientFrame{kind: {:resume, resume}})
    assert {_, %GW.ServerFrame{kind: {:invalid_session, %{resumable: false}}}} = Client.recv(late)
  end

  test "ошибки входа закрывают соединение кодами контракта", %{port: port} = ctx do
    expect_close = fn frame_or_raw, code ->
      client = Client.connect(port)
      {client, _hello} = Client.recv(client)

      client =
        case frame_or_raw do
          %GW.ClientFrame{} = frame -> Client.send_frame(client, frame)
          raw -> Client.send_raw(client, raw)
        end

      assert {_, {:closed, ^code}} = Client.recv(client)
    end

    sync = fn token, version ->
      %GW.ClientFrame{kind: {:sync, %GW.Sync{token: token, protocol_version: version}}}
    end

    expect_close.(sync.("kls_чужой", 1), 4003)
    expect_close.(sync.(ctx.user, 7), 4008)
    expect_close.(%GW.ClientFrame{kind: {:start_typing, %GW.StartTyping{}}}, 4002)
    expect_close.({:text, "привет"}, 4001)
    expect_close.({:binary, <<0xFF, 0xFF, 0xFF>>}, 4001)

    # Число вне предела контракта (transport.md § 1) — неразобранный кадр.
    too_big = %GW.StartTyping{channel_id: 0xFFFF_FFFF_FFFF_FFFF}
    expect_close.(%GW.ClientFrame{kind: {:start_typing, too_big}}, 4001)
  end

  test "пульс: ответ на Heartbeat, без пульса — 4007", %{port: port} = ctx do
    {client, _, _} = sync(port, ctx.user)

    client =
      Client.send_frame(client, %GW.ClientFrame{kind: {:heartbeat, %GW.Heartbeat{last_seq: 0}}})

    assert {client, %GW.ServerFrame{kind: {:heartbeat_ack, _}}} = Client.recv(client)
    Client.close(client)

    Application.put_env(:kitsulan, :gateway, heartbeat_interval_ms: 100)
    {silent, _, _} = sync(port, ctx.user)
    assert {_, {:closed, 4007}} = Client.recv(silent, 2_000)
  end

  test "отзыв устройства закрывает сессию кодом 4009", %{conn: conn, port: port} = ctx do
    {client, _, _} = sync(port, ctx.user)

    {:ok, _} =
      call(conn, "kitsulan.identity.v1.IdentityService", "Logout", %Id.LogoutRequest{},
        token: ctx.user
      )

    assert {_, {:closed, 4009}} = Client.recv(client)
  end

  test "создатель сообщества получает GuildCreated во все свои сессии",
       %{conn: conn, port: port} = ctx do
    {client, _, _} = sync(port, ctx.owner)

    {:ok, %{guild: created_guild}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Новая"}, token: ctx.owner)

    {_client, %GW.ServerFrame{kind: {:event, %{kind: {:guild_created, created}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:guild_created, _}}}}, &1)
      )

    assert created.snapshot.guild.guild_id == created_guild.guild_id
  end

  test "вступление в гильдию — GuildCreated, кик — GuildDeleted",
       %{conn: conn, port: port} = ctx do
    {client, _, _} = sync(port, ctx.user)

    {:ok, %{guild: second}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Вторая"}, token: ctx.owner)

    invite = %G.CreateInviteRequest{guild_id: second.guild_id}
    {:ok, %{invite: invite}} = call(conn, @guilds, "CreateInvite", invite, token: ctx.owner)

    {:ok, _} =
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
        token: ctx.user
      )

    {client, %GW.ServerFrame{kind: {:event, %{kind: {:guild_created, created}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:guild_created, _}}}}, &1)
      )

    assert created.snapshot.guild.name == "Вторая"

    kick = %G.KickMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id}
    {:ok, _} = call(conn, @guilds, "KickMember", kick, token: ctx.owner)

    {_client, %GW.ServerFrame{kind: {:event, %{kind: {:guild_deleted, gone}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:guild_deleted, _}}}}, &1)
      )

    assert gone.guild_id == ctx.guild_id
    refute gone.unavailable
  end

  # Смена прав (Р361): разница видимого, а не снимок.
  defp deny_view(ctx, channel_id) do
    %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: channel_id,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        deny: Kitsulan.Guilds.Permissions.mask([:view_channel])
      }
    }
  end

  defp open_view(ctx, channel_id) do
    %G.DeletePermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: channel_id,
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id
    }
  end

  defp event_kind(client, kind) do
    Client.recv_until(client, &match?(%GW.ServerFrame{kind: {:event, %{kind: {^kind, _}}}}, &1))
  end

  # Кадры за `ms` — виды событий.
  defp kinds_for(client, ms) do
    case Client.recv(client, ms) do
      {client, %GW.ServerFrame{kind: {:event, %{kind: {kind, _}}}}} ->
        [kind | kinds_for(client, ms)]

      {_client, :timeout} ->
        []

      {client, _other} ->
        kinds_for(client, ms)
    end
  end

  test "смена прав — канал появился или пропал, без снимка гильдии",
       %{conn: conn, port: port} = ctx do
    {client, _, _} = sync(port, ctx.user)
    say(conn, ctx.owner, ctx.secret, "до открытия")

    {:ok, _} =
      call(conn, @guilds, "DeletePermissionOverwrite", open_view(ctx, ctx.secret),
        token: ctx.owner
      )

    {client, %GW.ServerFrame{kind: {:event, %{kind: {:channel_created, created}}}}} =
      event_kind(client, :channel_created)

    assert created.channel.channel_id == ctx.secret
    assert created.channel.name == "тайный"

    # С головой потока: клиент знает, что в канале уже есть сообщение.
    assert created.state.pts > 0

    {:ok, _} =
      call(conn, @guilds, "SetPermissionOverwrite", deny_view(ctx, ctx.secret), token: ctx.owner)

    {client, %GW.ServerFrame{kind: {:event, %{kind: {:channel_deleted, deleted}}}}} =
      event_kind(client, :channel_deleted)

    assert deleted.channel_id == ctx.secret

    # Роли другого участника сменились — этой сессии ни снимка, ни каналов.
    role = %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "Совет"}
    {:ok, %{role: role}} = call(conn, @guilds, "CreateRole", role, token: ctx.owner)

    update = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.owner_id,
      replace_roles: true,
      role_ids: [role.role_id]
    }

    {:ok, _} = call(conn, @guilds, "UpdateMember", update, token: ctx.owner)
    kinds = kinds_for(client, 500)
    refute :guild_created in kinds
    refute :channel_created in kinds
    refute :channel_deleted in kinds
  end

  test "смена прав — ветки скрытого канала уходят и возвращаются",
       %{conn: conn, port: port} = ctx do
    request = %Kitsulan.Thread.V1.CreateThreadRequest{channel_id: ctx.public, name: "ветка"}

    {:ok, %{thread: thread}} =
      call(conn, "kitsulan.thread.v1.ThreadService", "CreateThread", request, token: ctx.user)

    {client, _, _} = sync(port, ctx.user)

    {:ok, _} =
      call(conn, @guilds, "SetPermissionOverwrite", deny_view(ctx, ctx.public), token: ctx.owner)

    kinds = kinds_for(client, 700)
    assert :thread_deleted in kinds
    assert :channel_deleted in kinds
    refute :guild_created in kinds

    {:ok, _} =
      call(conn, @guilds, "DeletePermissionOverwrite", open_view(ctx, ctx.public),
        token: ctx.owner
      )

    {client, %GW.ServerFrame{kind: {:event, %{kind: {:channel_created, _}}}}} =
      event_kind(client, :channel_created)

    {_client, %GW.ServerFrame{kind: {:event, %{kind: {:thread_created, back}}}}} =
      event_kind(client, :thread_created)

    assert back.thread.thread_id == thread.thread_id
    refute back.newly_created
  end

  test "смена прав — большая разница видимого приходит снимком",
       %{conn: conn, port: port} = ctx do
    category = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_CATEGORY,
      name: "склад"
    }

    {:ok, %{channel: category}} = call(conn, @guilds, "CreateChannel", category, token: ctx.owner)

    {:ok, _} =
      call(conn, @guilds, "SetPermissionOverwrite", deny_view(ctx, category.channel_id),
        token: ctx.owner
      )

    for n <- 1..101 do
      channel = %G.CreateChannelRequest{
        guild_id: ctx.guild_id,
        kind: :CHANNEL_KIND_TEXT,
        name: "полка-#{n}",
        parent_id: category.channel_id
      }

      {:ok, _} = call(conn, @guilds, "CreateChannel", channel, token: ctx.owner)
    end

    {client, _, _} = sync(port, ctx.user)

    {:ok, _} =
      call(conn, @guilds, "DeletePermissionOverwrite", open_view(ctx, category.channel_id),
        token: ctx.owner
      )

    {_client, %GW.ServerFrame{kind: {:event, %{kind: {:guild_created, created}}}}} =
      event_kind(client, :guild_created)

    # #общий, категория и её каналы; #тайный по-прежнему скрыт.
    assert length(created.snapshot.channels) == 1 + 1 + 101
  end

  test "прочитанное с другого устройства — ReadStateUpdated", %{conn: conn, port: port} = ctx do
    sent = say(conn, ctx.owner, ctx.public, "прочти меня")
    {client, ready, _} = sync(port, ctx.user)
    assert %{unread_count: 1} = Enum.find(ready.read_states, &(&1.channel_id == ctx.public))

    ack = %M.AckReadRequest{
      channel_id: ctx.public,
      message_id: sent.message.message_id
    }

    {:ok, _} = call(conn, @messages, "AckRead", ack, token: ctx.user)

    {_client, %GW.ServerFrame{kind: {:event, %{kind: {:read_state_updated, updated}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:read_state_updated, _}}}}, &1)
      )

    assert updated.read_state.unread_count == 0
  end
end
