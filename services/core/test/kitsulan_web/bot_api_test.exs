defmodule KitsulanWeb.BotAPITest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.{Bots, DeveloperApplications}
  alias Kitsulan.Identity.V1, as: I
  alias Kitsulan.Message.V1, as: M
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

    %{token: token, bot: bot, request: request, path: "/api/v10/channels/#{ctx.public}/messages"}
  end

  defp grant(c, opts) do
    assert {:ok, :ok} = Bots.guild(c.owner_id, :install, struct(c.request, opts))
  end

  defp req(c, method, path, body \\ %{}) do
    build_conn()
    |> put_req_header("authorization", "Bot " <> c.token)
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, method, path, Jason.encode!(body))
  end

  test "сессия пользователя не заменяет токен, каналы ограничены установкой и @everyone", c do
    assert req(%{c | token: c.owner}, :get, "/api/v1/users/@me").status == 401
    assert %{"id" => id, "bot" => true} = json_response(req(c, :get, "/api/v10/users/@me"), 200)
    assert id == to_string(c.bot)
    path = "/api/v1/guilds/#{c.guild_id}/channels"
    assert req(c, :get, path).status == 403
    grant(c, [])
    assert [%{"id" => channel}] = json_response(req(c, :get, path), 200)
    assert channel == to_string(c.public)
    assert req(c, :get, "/api/v1/channels/#{c.secret}").status == 404

    assert req(c, :post, "/api/v10/channels/#{c.secret}/messages", %{content: "hidden"}).status ==
             404

    assert {:ok, :ok} = Bots.guild(c.owner_id, :remove, c.request)
    assert req(c, :get, path).status == 403

    assert {:ok, _} =
             Bots.manage(c.owner_id, %I.ManageApplicationBotRequest{
               application_id: c.request.application_id,
               action: :BOT_ACTION_REVOKE
             })

    assert req(c, :get, "/api/v1/users/@me").status == 401
  end

  test "отправка без истории, изменение и удаление своих, пагинация и поиск", c do
    grant(c, [])
    say(c.conn, c.user, c.public, "human")

    assert %{"id" => id, "author" => %{"bot" => true}, "mention_everyone" => false} =
             json_response(req(c, :post, c.path, %{content: "@everyone build"}), 200)

    item = c.path <> "/" <> id
    assert req(c, :get, c.path).status == 403
    assert req(c, :get, item).status == 403

    assert %{"content" => "build fixed"} =
             json_response(req(c, :patch, item, %{content: "build fixed"}), 200)

    grant(c, history: true)
    assert %{"id" => ^id} = json_response(req(c, :get, item), 200)
    assert [%{"id" => ^id}, %{"id" => other}] = json_response(req(c, :get, c.path), 200)
    assert [%{"id" => ^other}] = json_response(req(c, :get, c.path <> "?before=" <> id), 200)

    assert [%{"id" => ^id}] =
             json_response(req(c, :get, c.path <> "?after=" <> other <> "&limit=1"), 200)

    assert req(c, :delete, c.path <> "/" <> other).status == 404
    assert req(c, :patch, c.path <> "/" <> other, %{content: "no"}).status == 404

    for {kind, content} <- [
          {:SEARCH_AUTHOR_TYPE_BOT, "build fixed"},
          {:SEARCH_AUTHOR_TYPE_USER, "human"}
        ] do
      r = %M.SearchMessagesRequest{
        scope: :SEARCH_SCOPE_GUILD,
        guild_id: c.guild_id,
        author_types: [kind]
      }

      assert {:ok, %{messages: [%{content: ^content}]}} =
               call(c.conn, "kitsulan.message.v1.MessageService", "SearchMessages", r,
                 token: c.user
               )
    end

    assert req(c, :delete, item).status == 204
    assert req(c, :get, item).status == 404
  end

  test "запрет отправки и проверка входа", c do
    grant(c, history: true, send: false)
    assert req(c, :post, c.path, %{content: "no"}).status == 403
    assert req(c, :get, c.path <> "?limit=101").status == 400
    assert req(c, :get, c.path <> "?after=1&before=2").status == 400
    assert req(c, :get, c.path <> "/18446744073709551615").status == 400
    grant(c, [])
    assert req(c, :post, c.path, %{content: "bad", embeds: [%{}]}).status == 400
    assert req(c, :post, c.path, %{content: "bad", attachments: [%{}]}).status == 400
    assert req(c, :post, c.path, %{content: " "}).status == 400
  end

  test "5.2.6: вложение при правке не меняет текст даже частично", c do
    grant(c, history: true)
    %{"id" => id} = json_response(req(c, :post, c.path, %{content: "original"}), 200)
    item = c.path <> "/" <> id
    file = %{id: "0", filename: "note.txt", upload_filename: "pending/note.txt"}

    assert req(c, :patch, item, %{content: "changed", attachments: [file]}).status == 400

    assert %{"content" => "original", "edited_timestamp" => nil} =
             json_response(req(c, :get, item), 200)
  end

  test "3.1.6: установка не даёт доступа к ЛС и публичным веткам", c do
    grant(c, history: true)

    {:ok, %{channel: dm}} =
      call(
        c.conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %Kitsulan.Direct.V1.OpenDirectChannelRequest{user_id: c.user_id}, token: c.owner)

    {:ok, %{thread: thread}} =
      call(
        c.conn,
        "kitsulan.thread.v1.ThreadService",
        "CreateThread",
        %Kitsulan.Thread.V1.CreateThreadRequest{channel_id: c.public, name: "test"},
        token: c.owner
      )

    for channel <- [dm.channel_id, thread.thread_id] do
      path = "/api/v10/channels/#{channel}"
      assert req(c, :get, path).status == 404
      assert req(c, :get, path <> "/messages").status == 404
      assert req(c, :post, path <> "/messages", %{content: "no"}).status == 404
    end

    for ids <- [[], [c.guild_id]] do
      settings = %Kitsulan.Settings.V1.SetUserSettingsRequest{
        restricted_guilds: %Kitsulan.Settings.V1.RestrictedGuilds{guild_ids: ids}
      }

      assert {:ok, _} =
               call(c.conn, "kitsulan.settings.v1.SettingsService", "SetUserSettings", settings,
                 token: c.user
               )

      assert req(c, :post, "/api/v10/users/@me/channels", %{recipient_id: to_string(c.user_id)}).status ==
               404
    end
  end

  test "сообщение доходит до участника, изменения прав канала сразу ограничивают бота", c do
    grant(c, history: true)
    {client, _, _} = sync(c.port, c.user)
    assert req(c, :post, c.path, %{content: "event"}).status == 200
    {client, %{kind: {:event, %{kind: {:message_created, event}}}}} = next_event(client)
    assert event.message.author_id == c.bot
    assert event.message.content == "event"
    KitsulanWeb.GatewayClient.close(client)

    alias Kitsulan.Guild.V1, as: G

    hide = %G.SetPermissionOverwriteRequest{
      guild_id: c.guild_id,
      channel_id: c.public,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: c.guild_id,
        deny: Kitsulan.Guilds.Permissions.mask([:read_history, :send_messages])
      }
    }

    assert {:ok, _} =
             call(c.conn, "kitsulan.guild.v1.GuildService", "SetPermissionOverwrite", hide,
               token: c.owner
             )

    assert req(c, :get, "/api/v10/channels/#{c.public}").status == 200
    assert req(c, :get, c.path).status == 403
    assert req(c, :post, c.path, %{content: "no"}).status == 403
  end

  test "при замене перестаёт действовать старый токен, новый наследует только текущие права", c do
    grant(c, history: true)

    {:ok, new} =
      Bots.manage(c.owner_id, %I.ManageApplicationBotRequest{
        application_id: c.request.application_id,
        action: :BOT_ACTION_ROTATE
      })

    assert req(c, :get, c.path).status == 401
    assert req(%{c | token: new}, :get, c.path).status == 200
    grant(c, history: false)
    assert req(%{c | token: new}, :get, c.path).status == 403
  end

  if System.get_env("KL_DISCORD_REST_MODULES") do
    @tag timeout: 30_000
    test "настоящий @discordjs/rest через HTTP и Endpoint", c do
      grant(c, history: true)
      path = Path.expand("../support/discord_rest.cjs", __DIR__)
      args = Enum.map([c.port, c.guild_id, c.public, c.bot], &to_string/1)

      {output, status} =
        System.cmd("node", [path | args],
          env: [
            {"NODE_PATH", System.fetch_env!("KL_DISCORD_REST_MODULES")},
            {"KL_TEST_BOT_TOKEN", c.token}
          ],
          stderr_to_stdout: true
        )

      assert status == 0, output
      assert output =~ "OK"
    end
  end
end
