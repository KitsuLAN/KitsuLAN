defmodule KitsulanWeb.GatewayTest do
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.RpcHelpers

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"

  setup_all do
    {server, port} = Client.start_server()
    on_exit(fn -> Process.exit(server, :normal) end)
    {:ok, port: port}
  end

  setup :put_client_ip

  setup do
    on_exit(fn ->
      for sup <- [Guilds.Supervisor, KitsulanWeb.Gateway.Supervisor],
          {_, pid, _, _} <- DynamicSupervisor.which_children(sup),
          do: DynamicSupervisor.terminate_child(sup, pid)

      Application.delete_env(:kitsulan, :gateway)
    end)
  end

  # Владелец; гильдия с #общий и #тайный (закрыт для @everyone);
  # второй пользователь по инвайту.
  setup %{conn: conn} do
    setup_request = %Inst.SetupInstanceRequest{
      setup_code: SetupCode.issue(),
      instance_name: "Нора",
      admin_handle: "owner",
      admin_password: "пароль-владельца"
    }

    {:ok, setup} =
      call(conn, "kitsulan.instance.v1.InstanceService", "SetupInstance", setup_request)

    owner = setup.session.token

    create = %G.CreateGuildRequest{
      name: "Нора",
      initial_channels: [
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "общий"},
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "тайный"}
      ]
    }

    {:ok, %{guild: guild}} = call(conn, @guilds, "CreateGuild", create, token: owner)
    {:ok, state} = Guilds.state(guild.guild_id)
    channels = Map.new(state.channels, fn {id, c} -> {c.name, id} end)

    hide = %G.SetPermissionOverwriteRequest{
      guild_id: guild.guild_id,
      channel_id: channels["тайный"],
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: guild.guild_id,
        deny: Permissions.mask([:view_channel])
      }
    }

    {:ok, _} = call(conn, @guilds, "SetPermissionOverwrite", hide, token: owner)

    invite = %G.CreateInviteRequest{guild_id: guild.guild_id}
    {:ok, %{invite: invite}} = call(conn, @guilds, "CreateInvite", invite, token: owner)

    register = %Id.RegisterRequest{
      handle: "fox",
      password: "пароль-лисы",
      instance_invite: invite.code
    }

    {:ok, user} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)

    {:ok,
     owner: owner,
     user: user.session.token,
     user_id: user.user.user_id,
     guild_id: guild.guild_id,
     public: channels["общий"],
     secret: channels["тайный"]}
  end

  # --- Помощники ---

  defp identify(port, token) do
    client = Client.connect(port)
    {client, %GW.ServerFrame{kind: {:hello, hello}}} = Client.recv(client)

    client =
      Client.send_frame(client, %GW.ClientFrame{
        kind: {:identify, %GW.Identify{token: token, protocol_version: 1}}
      })

    {client, %GW.ServerFrame{seq: 0, kind: {:ready, ready}}} = Client.recv(client)
    {client, ready, hello}
  end

  defp say(conn, ctx, token, channel, content, nonce \\ 0) do
    request = %M.SendMessageRequest{
      guild_id: ctx.guild_id,
      channel_id: channel,
      content: content,
      nonce: nonce
    }

    {:ok, sent} = call(conn, @messages, "SendMessage", request, token: token)
    sent
  end

  defp next_event(client, timeout \\ 2_000) do
    Client.recv_until(client, &match?(%GW.ServerFrame{kind: {:event, _}}, &1), timeout)
  end

  # --- Тесты ---

  test "Hello, Identify и Ready: только видимые каналы", %{port: port} = ctx do
    {client, ready, hello} = identify(port, ctx.user)

    assert hello.min_protocol_version == 1 and hello.heartbeat_interval_ms > 0
    assert ready.user.handle == "fox"
    assert byte_size(ready.session_id) == 16

    assert [snapshot] = ready.guilds
    assert Enum.map(snapshot.channels, & &1.name) == ["общий"]
    assert [%{channel_id: public}] = snapshot.channel_states
    assert public == ctx.public
    assert snapshot.member_count == 2
    assert [%{channel_id: ^public, unread_count: 0}] = ready.read_states

    Client.close(client)
  end

  test "события другого клиента: seq подряд, тайное не приходит, nonce — автору",
       %{conn: conn, port: port} = ctx do
    {user, _, _} = identify(port, ctx.user)
    {owner, _, _} = identify(port, ctx.owner)

    say(conn, ctx, ctx.owner, ctx.public, "привет", 777)
    say(conn, ctx, ctx.owner, ctx.secret, "секрет")
    say(conn, ctx, ctx.owner, ctx.public, "ещё")

    {user, %GW.ServerFrame{seq: 1, kind: {:event, %{kind: {:message_created, first}}}}} =
      next_event(user)

    {user, %GW.ServerFrame{seq: 2, kind: {:event, %{kind: {:message_created, second}}}}} =
      next_event(user)

    assert first.message.content == "привет" and first.message.nonce == 0
    assert [%{handle: "owner"}] = first.users
    assert second.message.content == "ещё"
    assert second.pts == first.pts + 1

    # Тайный канал пользователю не виден — ничего больше не пришло.
    assert {_user, :timeout} = next_event(user, 300)

    {owner, %GW.ServerFrame{kind: {:event, %{kind: {:message_created, own}}}}} = next_event(owner)
    assert own.message.nonce == 777

    Client.close(owner)
  end

  test "разрыв и Resume без потерь", %{conn: conn, port: port} = ctx do
    {client, ready, _} = identify(port, ctx.user)

    say(conn, ctx, ctx.owner, ctx.public, "до разрыва")
    {client, %GW.ServerFrame{seq: 1}} = next_event(client)
    Client.close(client)

    say(conn, ctx, ctx.owner, ctx.public, "пока не было")
    say(conn, ctx, ctx.owner, ctx.public, "и это")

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

  test "Resume: чужая или истёкшая сессия — InvalidSession, лишний seq — 4005",
       %{port: port} = ctx do
    Application.put_env(:kitsulan, :gateway, resume_window_ms: 100)
    {client, ready, _} = identify(port, ctx.user)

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

    assert {_, %GW.ServerFrame{kind: {:invalid_session, %{resumable: false}}}} =
             Client.recv(unknown)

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

    identify = fn token, version ->
      %GW.ClientFrame{kind: {:identify, %GW.Identify{token: token, protocol_version: version}}}
    end

    expect_close.(identify.("kls_чужой", 1), 4003)
    expect_close.(identify.(ctx.user, 7), 4008)
    expect_close.(%GW.ClientFrame{kind: {:start_typing, %GW.StartTyping{}}}, 4002)
    expect_close.({:text, "привет"}, 4001)
    expect_close.({:binary, <<0xFF, 0xFF, 0xFF>>}, 4001)
  end

  test "пульс: ответ на Heartbeat, без пульса — 4007", %{port: port} = ctx do
    {client, _, _} = identify(port, ctx.user)

    client =
      Client.send_frame(client, %GW.ClientFrame{kind: {:heartbeat, %GW.Heartbeat{last_seq: 0}}})

    assert {client, %GW.ServerFrame{kind: {:heartbeat_ack, _}}} = Client.recv(client)
    Client.close(client)

    Application.put_env(:kitsulan, :gateway, heartbeat_interval_ms: 100)
    {silent, _, _} = identify(port, ctx.user)
    assert {_, {:closed, 4007}} = Client.recv(silent, 2_000)
  end

  test "отзыв устройства закрывает сессию кодом 4009", %{conn: conn, port: port} = ctx do
    {client, _, _} = identify(port, ctx.user)

    {:ok, _} =
      call(conn, "kitsulan.identity.v1.IdentityService", "Logout", %Id.LogoutRequest{},
        token: ctx.user
      )

    assert {_, {:closed, 4009}} = Client.recv(client)
  end

  test "вступление в гильдию — GuildCreated, кик — GuildDeleted",
       %{conn: conn, port: port} = ctx do
    {client, _, _} = identify(port, ctx.user)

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

  test "смена прав — свежий снимок гильдии", %{conn: conn, port: port} = ctx do
    {client, _, _} = identify(port, ctx.user)

    open = %G.DeletePermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.secret,
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id
    }

    {:ok, _} = call(conn, @guilds, "DeletePermissionOverwrite", open, token: ctx.owner)

    {_client, %GW.ServerFrame{kind: {:event, %{kind: {:guild_created, created}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:guild_created, _}}}}, &1)
      )

    assert Enum.sort(Enum.map(created.snapshot.channels, & &1.name)) == ["общий", "тайный"]
  end

  test "прочитанное с другого устройства — ReadStateUpdated", %{conn: conn, port: port} = ctx do
    sent = say(conn, ctx, ctx.owner, ctx.public, "прочти меня")
    {client, ready, _} = identify(port, ctx.user)
    assert [%{unread_count: 1}] = ready.read_states

    ack = %M.AckReadRequest{
      guild_id: ctx.guild_id,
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
