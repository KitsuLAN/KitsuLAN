defmodule KitsulanWeb.BotGatewayTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.{Bots, DeveloperApplications}
  alias Kitsulan.Identity.V1, as: I
  alias KitsulanWeb.GatewayClient, as: WS
  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup ctx do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    {:ok, app} = DeveloperApplications.create(ctx.owner_id, "Test bot")

    {:ok, token} =
      Bots.manage(ctx.owner_id, %I.ManageApplicationBotRequest{
        action: :BOT_ACTION_CREATE,
        application_id: app.id,
        request_send: true,
        request_history: true
      })

    {:ok, bot} = Bots.authenticate(token)

    request = %I.InstallGuildBotRequest{
      guild_id: ctx.guild_id,
      application_id: app.id,
      bot_id: bot,
      send: true
    }

    {:ok, :ok} = Bots.guild(ctx.owner_id, :install, request)
    %{token: token, bot: bot, request: request}
  end

  defp action(c, op) do
    call(
      c.conn,
      "kitsulan.identity.v1.IdentityService",
      "ManageApplicationBot",
      %I.ManageApplicationBotRequest{application_id: c.request.application_id, action: op},
      token: c.owner
    )
  end

  defp grant(c, value) do
    Bots.guild(c.owner_id, :install, %{c.request | live: value})
  end

  defp allow(c) do
    assert {:ok, %{token: ""}} = action(c, :BOT_ACTION_REQUEST_LIVE)
    assert {:ok, :ok} = grant(c, true)
  end

  defp frame(client, op, data),
    do: WS.send_raw(client, {:text, Jason.encode!(%{op: op, d: data})})

  defp hello(c) do
    client = WS.connect(c.port, "/api/v10/gateway/ws?v=10&encoding=json")
    {client, %{"op" => 10}} = WS.recv(client)
    client
  end

  defp enter(c, intents \\ 33281) do
    ws = frame(hello(c), 2, %{token: c.token, intents: intents})
    {ws, %{"op" => 0, "t" => "READY", "s" => 1}} = WS.recv(ws)

    {ws, %{"t" => "GUILD_CREATE", "s" => 2, "d" => %{"channels" => [%{"id" => cid}]}}} =
      WS.recv(ws)

    assert cid == to_string(c.public)
    ws
  end

  test "перевод на роль открывает видимые ветки без переподключения и без согласия на текст", c do
    {:ok, %{thread: t}} =
      call(
        c.conn,
        "kitsulan.thread.v1.ThreadService",
        "CreateThread",
        %Kitsulan.Thread.V1.CreateThreadRequest{channel_id: c.public, name: "topic"},
        token: c.owner
      )

    id = to_string(t.thread_id)
    ws = enter(c)
    assert {:ok, :ok} = Bots.guild(c.owner_id, :install, %{c.request | use_role: true})
    {ws, %{"t" => "THREAD_CREATE", "d" => %{"id" => ^id}}} = WS.recv(ws)
    say(c.conn, c.user, t.thread_id, "no consent")
    {ws, :timeout} = WS.recv(ws, 150)
    WS.close(ws)
  end

  test "роль, активная ветка, изменение доступа и архив на открытом Gateway", c do
    assert {:ok, _} = action(c, :BOT_ACTION_REQUEST_LIVE)

    assert {:ok, :ok} =
             Bots.guild(c.owner_id, :install, %{c.request | use_role: true, live: true})

    assert {:ok, [%{role_id: role}]} = Bots.guild(c.owner_id, :list, c.request)
    service = "kitsulan.thread.v1.ThreadService"

    assert {:ok, %{thread: t}} =
             call(
               c.conn,
               service,
               "CreateThread",
               %Kitsulan.Thread.V1.CreateThreadRequest{channel_id: c.public, name: "topic"},
               token: c.owner
             )

    id = to_string(t.thread_id)
    ws = frame(hello(c), 2, %{token: c.token, intents: 33281})
    {ws, %{"t" => "READY"}} = WS.recv(ws)
    bot_id = to_string(c.bot)

    {ws,
     %{
       "t" => "GUILD_CREATE",
       "d" => %{
         "threads" => [%{"id" => ^id}],
         "roles" => [_, %{"managed" => true, "tags" => %{"bot_id" => ^bot_id}}]
       }
     }} = WS.recv(ws)

    say(c.conn, c.user, t.thread_id, "reply")

    {ws, %{"t" => "MESSAGE_CREATE", "d" => %{"channel_id" => ^id, "content" => "reply"}}} =
      WS.recv(ws)

    view = Kitsulan.Guilds.Permissions.mask([:view_channel])

    change = fn allow, deny ->
      assert {:ok, _} =
               call(
                 c.conn,
                 "kitsulan.guild.v1.GuildService",
                 "SetPermissionOverwrite",
                 %Kitsulan.Guild.V1.SetPermissionOverwriteRequest{
                   guild_id: c.guild_id,
                   channel_id: c.public,
                   overwrite: %Kitsulan.Guild.V1.PermissionOverwrite{
                     target: :OVERWRITE_TARGET_ROLE,
                     target_id: role,
                     allow: allow,
                     deny: deny
                   }
                 },
                 token: c.owner
               )
    end

    change.(0, view)
    {ws, %{"t" => "THREAD_DELETE", "d" => %{"id" => ^id}}} = WS.recv(ws)
    say(c.conn, c.user, t.thread_id, "hidden")
    {ws, :timeout} = WS.recv(ws, 150)
    change.(view, 0)
    {ws, %{"t" => "THREAD_CREATE", "d" => %{"id" => ^id}}} = WS.recv(ws)

    assert {:ok, _} =
             call(
               c.conn,
               service,
               "UpdateThread",
               %Kitsulan.Thread.V1.UpdateThreadRequest{thread_id: t.thread_id, archived: true},
               token: c.owner
             )

    {ws,
     %{"t" => "THREAD_UPDATE", "d" => %{"id" => ^id, "thread_metadata" => %{"archived" => true}}}} =
      WS.recv(ws)

    WS.close(ws)
  end

  defp resumable(c, intents \\ 33281) do
    allow(c)
    ws = frame(hello(c), 2, %{token: c.token, intents: intents})
    {ws, %{"t" => "READY", "d" => %{"session_id" => sid}}} = WS.recv(ws)
    {ws, %{"t" => "GUILD_CREATE", "s" => seq}} = WS.recv(ws)
    [pid] = :pg.get_members(Kitsulan.BotEvents, {:session, sid})
    {ws, pid, %{token: c.token, session_id: sid, seq: seq}}
  end

  defp disconnect(ws, pid) do
    WS.close(ws)

    assert Enum.any?(1..100, fn _ ->
             Process.sleep(5)
             is_nil(:sys.get_state(pid).socket)
           end)
  end

  defp invalid(c, d) do
    {ws, %{"op" => 9, "d" => false}} = WS.recv(frame(hello(c), 6, d))
    WS.close(ws)
  end

  test "RESUME повторяет создание, изменение и удаление по порядку, без права на историю", c do
    {ws, pid, d} = resumable(c)
    invalid(c, d)
    disconnect(ws, pid)

    post = fn method, path, text ->
      build_conn()
      |> put_req_header("authorization", "Bot " <> c.token)
      |> put_req_header("content-type", "application/json")
      |> dispatch(
        @endpoint,
        method,
        "/api/v10/channels/#{c.public}/messages" <> path,
        Jason.encode!(%{content: text})
      )
    end

    %{"id" => id} = json_response(post.(:post, "", "first"), 200)
    assert post.(:patch, "/" <> id, "edit").status == 200
    assert post.(:delete, "/" <> id, "").status == 204
    assert post.(:get, "", "").status == 403
    invalid(c, %{d | seq: 99})
    invalid(c, %{d | token: "klb_" <> String.duplicate("x", 43)})
    ws = frame(hello(c), 6, d)

    {ws, %{"t" => "MESSAGE_CREATE", "s" => 3, "d" => %{"id" => ^id, "content" => "first"}}} =
      WS.recv(ws)

    {ws, %{"t" => "MESSAGE_UPDATE", "s" => 4, "d" => %{"id" => ^id, "content" => "edit"}}} =
      WS.recv(ws)

    {ws, %{"t" => "MESSAGE_DELETE", "s" => 5, "d" => %{"id" => ^id}}} = WS.recv(ws)
    {ws, %{"t" => "RESUMED", "s" => 6}} = WS.recv(ws)
    disconnect(ws, pid)
    ws = frame(hello(c), 6, %{d | seq: 6})
    {ws, %{"t" => "RESUMED", "s" => 7}} = WS.recv(ws)
    say(c.conn, c.user, c.public, "after")
    {ws, %{"t" => "MESSAGE_CREATE", "s" => 8, "d" => %{"content" => "after"}}} = WS.recv(ws)
    WS.close(ws)
  end

  @tag env: [gateway: [max_buffer_events: 1]]
  test "RESUME отказывает за пределом окна и не расширяет intents", c do
    {ws, pid, d} = resumable(c, 513)
    say(c.conn, c.user, c.public, "before")
    {ws, %{"s" => 3}} = WS.recv(ws)
    disconnect(ws, pid)
    say(c.conn, c.user, c.public, "secret")
    invalid(c, d)
    ws = frame(hello(c), 6, Map.merge(d, %{seq: 3, intents: 33281}))
    {ws, %{"s" => 4, "d" => %{"content" => ""}}} = WS.recv(ws)
    {ws, %{"s" => 5, "t" => "RESUMED"}} = WS.recv(ws)
    WS.close(ws)
  end

  @tag env: [gateway: [resume_window_ms: 50]]
  test "после истечения окна RESUME сессия и её подписки удаляются", c do
    {ws, pid, d} = resumable(c)
    monitor = Process.monitor(pid)
    WS.close(ws)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}, 1000
    invalid(c, d)
  end

  @tag env: [gateway: [max_buffer_bytes: 10]]
  test "RESUME не выдаёт неполный повтор при превышении лимита байтов", c do
    {ws, pid, d} = resumable(c)
    say(c.conn, c.user, c.public, "large")
    {ws, %{"s" => 3}} = WS.recv(ws)
    disconnect(ws, pid)
    invalid(c, d)
  end

  test "RESUME проверяет текущую видимость ветки и сообщения без GUILDS", c do
    c = %{c | request: %{c.request | use_role: true}}
    {ws, pid, d} = resumable(c, 33280)
    disconnect(ws, pid)

    {:ok, %{thread: t}} =
      call(
        c.conn,
        "kitsulan.thread.v1.ThreadService",
        "CreateThread",
        %Kitsulan.Thread.V1.CreateThreadRequest{channel_id: c.public, name: "topic"},
        token: c.owner
      )

    say(c.conn, c.user, t.thread_id, "private after change")
    assert :sys.get_state(pid).seq == 4
    assert {:ok, [%{role_id: role}]} = Bots.guild(c.owner_id, :list, c.request)

    assert {:ok, _} =
             call(
               c.conn,
               "kitsulan.guild.v1.GuildService",
               "SetPermissionOverwrite",
               %Kitsulan.Guild.V1.SetPermissionOverwriteRequest{
                 guild_id: c.guild_id,
                 channel_id: c.public,
                 overwrite: %Kitsulan.Guild.V1.PermissionOverwrite{
                   target: :OVERWRITE_TARGET_ROLE,
                   target_id: role,
                   deny: Kitsulan.Guilds.Permissions.mask([:view_channel])
                 }
               },
               token: c.owner
             )

    invalid(c, d)
  end

  test "RESUME повторяет событие создания публичной ветки перед сообщением", c do
    c = %{c | request: %{c.request | use_role: true}}
    {ws, pid, d} = resumable(c)
    disconnect(ws, pid)

    {:ok, %{thread: t}} =
      call(
        c.conn,
        "kitsulan.thread.v1.ThreadService",
        "CreateThread",
        %Kitsulan.Thread.V1.CreateThreadRequest{channel_id: c.public, name: "topic"},
        token: c.owner
      )

    id = to_string(t.thread_id)
    say(c.conn, c.user, t.thread_id, "reply")
    ws = frame(hello(c), 6, d)
    {ws, %{"t" => "THREAD_CREATE", "s" => 3, "d" => %{"id" => ^id}}} = WS.recv(ws)
    parent = to_string(c.public)
    {ws, %{"t" => "MESSAGE_CREATE", "s" => 4, "d" => %{"channel_id" => ^parent}}} = WS.recv(ws)

    {ws,
     %{"t" => "MESSAGE_CREATE", "s" => 5, "d" => %{"channel_id" => ^id, "content" => "reply"}}} =
      WS.recv(ws)

    {ws, %{"t" => "RESUMED", "s" => 6}} = WS.recv(ws)
    WS.close(ws)
  end

  test "DIRECT_MESSAGES отдельно от событий сообщества, повтор ЛС проверяет доступ заново", c do
    assert {:ok, :ok} = grant(c, false)
    assert {:ok, %{participant: %{channel_id: cid}}} = Kitsulan.Direct.open(c.user_id, c.bot)
    ws = frame(hello(c), 2, %{token: c.token, intents: 4096})
    {ws, %{"t" => "READY", "d" => %{"session_id" => sid}}} = WS.recv(ws)
    {ws, %{"t" => "GUILD_CREATE"}} = WS.recv(ws)
    [pid] = :pg.get_members(Kitsulan.BotEvents, {:session, sid})
    other = enter(c)
    say(c.conn, c.user, cid, "hello")
    {ws, %{"t" => "MESSAGE_CREATE", "s" => 3, "d" => %{"content" => "hello"} = m}} = WS.recv(ws)
    refute Map.has_key?(m, "guild_id")
    {other, :timeout} = WS.recv(other, 150)
    WS.close(other)
    disconnect(ws, pid)
    say(c.conn, c.user, cid, "gap")
    resume = %{token: c.token, session_id: sid, seq: 3}
    ws = frame(hello(c), 6, resume)
    {ws, %{"t" => "MESSAGE_CREATE", "s" => 4, "d" => %{"content" => "gap"}}} = WS.recv(ws)
    {ws, %{"t" => "RESUMED", "s" => 5}} = WS.recv(ws)
    disconnect(ws, pid)
    say(c.conn, c.user, cid, "secret")
    assert :sys.get_state(pid).seq == 6

    settings = %Kitsulan.Settings.V1.SetUserSettingsRequest{
      bot_restricted_guilds: %Kitsulan.Settings.V1.RestrictedGuilds{guild_ids: [c.guild_id]}
    }

    assert {:ok, _} =
             call(c.conn, "kitsulan.settings.v1.SettingsService", "SetUserSettings", settings,
               token: c.user
             )

    invalid(c, %{resume | seq: 5})
  end

  test "идентификация и пульс, неверный RESUME, отключение по отзыву токена", c do
    {_, {:closed, 4004}} = WS.recv(frame(hello(c), 2, %{token: c.user, intents: 0}))
    {ws, %{"op" => 9, "d" => false}} = WS.recv(frame(hello(c), 6, %{}))
    WS.close(ws)
    ws = enter(c)
    {ws, %{"op" => 11}} = WS.recv(frame(ws, 1, 2))
    assert {:ok, _} = action(c, :BOT_ACTION_REVOKE)
    {_, {:closed, 4004}} = WS.recv(ws)
    {_, {:closed, 4004}} = WS.recv(frame(hello(c), 2, %{token: c.token, intents: 33281}))
  end

  test "5.2.6: после отзыва прав во время разрыва повтор недоступен", c do
    allow(c)
    ws = frame(hello(c), 2, %{token: c.token, intents: 33281})
    {ws, %{"t" => "READY", "d" => %{"session_id" => sid}}} = WS.recv(ws)
    {ws, %{"t" => "GUILD_CREATE", "s" => seq}} = WS.recv(ws)
    WS.close(ws)
    say(c.conn, c.user, c.public, "gap")
    assert {:ok, :ok} = grant(c, false)

    resume = %{token: c.token, session_id: sid, seq: seq}
    {ws, %{"op" => 9, "d" => false}} = WS.recv(frame(hello(c), 6, resume))
    WS.close(ws)
    ws = enter(c)
    say(c.conn, c.user, c.public, "denied")
    {ws, :timeout} = WS.recv(ws, 150)
    assert {:ok, :ok} = grant(c, true)
    {ws, %{"op" => 11}} = WS.recv(frame(ws, 1, 2))
    say(c.conn, c.user, c.public, "new")
    {ws, %{"t" => "MESSAGE_CREATE", "d" => %{"content" => "new"}}} = WS.recv(ws)
    WS.close(ws)
  end

  test "запрос и выдача отдельно от истории, отзыв на открытом соединении", c do
    assert {:error, %{code: :invalid_argument}} = grant(c, true)
    ws = enter(c)
    say(c.conn, c.user, c.public, "before")
    {ws, :timeout} = WS.recv(ws, 150)
    assert {:ok, _} = action(c, :BOT_ACTION_REQUEST_LIVE)
    say(c.conn, c.user, c.public, "before approval")
    {ws, :timeout} = WS.recv(ws, 150)
    assert {:ok, :ok} = grant(c, true)
    {ws, %{"op" => 11}} = WS.recv(frame(ws, 1, 2))
    say(c.conn, c.owner, c.secret, "secret")
    say(c.conn, c.user, c.public, "approved")
    {ws, %{"t" => "MESSAGE_CREATE", "s" => 3, "d" => %{"content" => "approved"}}} = WS.recv(ws)
    assert {:ok, :ok} = grant(c, false)
    say(c.conn, c.user, c.public, "after")
    {ws, :timeout} = WS.recv(ws, 200)
    WS.close(ws)
  end

  test "без MESSAGE_CONTENT тело скрыто, без GUILD_MESSAGES нет событий", c do
    allow(c)
    ws = enter(c, 513)
    say(c.conn, c.user, c.public, "redacted")
    {ws, %{"d" => %{"content" => ""}}} = WS.recv(ws)
    WS.close(ws)
    ws = enter(c, 1)
    say(c.conn, c.user, c.public, "none")
    {ws, :timeout} = WS.recv(ws, 150)
    WS.close(ws)
  end

  test "изменение старого сообщения не даёт доступ к прошлому", c do
    allow(c)

    post = fn method, path ->
      build_conn()
      |> put_req_header("authorization", "Bot " <> c.token)
      |> put_req_header("content-type", "application/json")
      |> dispatch(
        @endpoint,
        method,
        "/api/v10/channels/#{c.public}/messages" <> path,
        Jason.encode!(%{content: "bot message"})
      )
    end

    %{"id" => old} = json_response(post.(:post, ""), 200)
    ws = enter(c)
    assert post.(:patch, "/" <> old).status == 200
    assert post.(:delete, "/" <> old).status == 204
    %{"id" => id} = json_response(post.(:post, ""), 200)
    {ws, %{"t" => "MESSAGE_CREATE", "d" => %{"id" => ^id}}} = WS.recv(ws)
    assert post.(:patch, "/" <> id).status == 200
    {ws, %{"t" => "MESSAGE_UPDATE", "d" => %{"id" => ^id}}} = WS.recv(ws)
    assert post.(:delete, "/" <> id).status == 204
    {ws, %{"t" => "MESSAGE_DELETE", "d" => %{"id" => ^id}}} = WS.recv(ws)
    assert post.(:get, "").status == 403
    WS.close(ws)
  end

  test "nonce SDK исключает повторную рассылку, другой текст не заменяет оригинал", c do
    allow(c)
    ws = enter(c)

    post = fn text ->
      build_conn()
      |> put_req_header("authorization", "Bot " <> c.token)
      |> put_req_header("content-type", "application/json")
      |> dispatch(
        @endpoint,
        :post,
        "/api/v10/channels/#{c.public}/messages",
        Jason.encode!(%{content: text, nonce: "18446744073709551615", enforce_nonce: true})
      )
    end

    %{"id" => id, "nonce" => "18446744073709551615"} = json_response(post.("once"), 200)
    %{"id" => ^id} = json_response(post.("once"), 200)
    assert post.("different").status == 400
    {ws, %{"t" => "MESSAGE_CREATE", "d" => %{"id" => ^id}}} = WS.recv(ws)
    {ws, :timeout} = WS.recv(ws, 150)
    WS.close(ws)
  end

  test "выданная история сама по себе не включает события, после удаления установки нет доступа",
       c do
    assert {:ok, :ok} =
             Bots.guild(c.owner_id, :install, %{c.request | history: true, send: false})

    ws = enter(c)
    say(c.conn, c.user, c.public, "history only")
    {ws, :timeout} = WS.recv(ws, 150)
    allow(c)
    {ws, %{"op" => 11}} = WS.recv(frame(ws, 1, 2))
    say(c.conn, c.user, c.public, "live")
    {ws, %{"t" => "MESSAGE_CREATE"}} = WS.recv(ws)
    assert {:ok, :ok} = Bots.guild(c.owner_id, :remove, c.request)
    {ws, %{"t" => "GUILD_DELETE"}} = WS.recv(ws)
    say(c.conn, c.user, c.public, "removed")
    {ws, :timeout} = WS.recv(ws, 150)
    WS.close(ws)
  end

  if System.get_env("KL_BOT_SDK_DIR") do
    defp reconnect(app, attempts \\ 500)
    defp reconnect(_, 0), do: :timeout

    defp reconnect(app, attempts) do
      Process.sleep(20)

      with [pid] <- :pg.get_members(Kitsulan.BotEvents, {:app, app}),
           %{socket: socket, seq: seq} when is_pid(socket) and seq >= 3 <- :sys.get_state(pid) do
        send(socket, {:dispatch, pid, [{:text, Jason.encode!(%{op: 7, d: nil})}]})
        :ok
      else
        _ -> reconnect(app, attempts - 1)
      end
    end

    for sdk <- ["discord.js", "discord.py"] do
      @tag timeout: 35_000
      test "SDK #{sdk}", c do
        allow(c)
        root = System.fetch_env!("KL_BOT_SDK_DIR")

        {binary, script} =
          if unquote(sdk) == "discord.js",
            do: {"node", "gateway_js.cjs"},
            else: {Path.join(root, ".venv/bin/python"), "gateway_py.py"}

        args = [
          Path.expand("../support/" <> script, __DIR__),
          to_string(c.port),
          to_string(c.public),
          to_string(c.user_id)
        ]

        trigger = Task.async(fn -> reconnect(c.request.application_id) end)

        {output, status} =
          System.cmd(binary, args,
            env: [{"NODE_PATH", Path.join(root, "node_modules")}, {"KL_TEST_BOT_TOKEN", c.token}],
            stderr_to_stdout: true
          )

        assert status == 0, String.replace(output, c.token, "[token]")
        assert Task.await(trigger) == :ok
        assert output =~ "LIVE"
        assert output =~ "RESUMED"
        assert output =~ "DM_OK"
      end
    end
  end
end
