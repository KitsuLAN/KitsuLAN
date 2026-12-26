defmodule KitsulanWeb.IncomingWebhookTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Thread.V1, as: T
  alias Kitsulan.{Repo, ShortLinks}

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    :ok
  end

  defp rpc(ctx, name, request),
    do: call(ctx.conn, "kitsulan.guild.v1.GuildService", name, request, token: ctx.owner)

  defp create(ctx) do
    {:ok, resp} =
      rpc(ctx, "CreateIncomingWebhook", %G.CreateIncomingWebhookRequest{
        channel_id: ctx.public,
        name: "CI"
      })

    resp
  end

  defp send_hook(token, body, suffix \\ "", key \\ nil) do
    c = build_conn() |> put_req_header("content-type", "application/json")
    c = if key, do: put_req_header(c, "idempotency-key", key), else: c
    post(c, "/webhooks/" <> token <> suffix, Jason.encode!(body))
  end

  defp git(token, provider, event, body, extra \\ []) do
    headers = [{"content-type", "application/json"}, {"x-#{provider}-event", event} | extra]
    conn = Enum.reduce(headers, build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)
    post(conn, "/webhooks/#{token}/#{provider}?wait=true", Jason.encode!(body))
  end

  test "GitHub ping и повторы, без тела коммитов и почты", ctx do
    %{token: token} = create(ctx)
    assert git(token, "github", "ping", %{}).status == 204
    assert git("klw_" <> String.duplicate("x", 43), "github", "ping", %{}).status == 404
    assert history(ctx, ctx.public) == []

    push = %{
      repository: %{full_name: "org/game"},
      ref: "refs/heads/main",
      after: String.duplicate("a", 40),
      commits: [
        %{message: String.duplicate("x", 40_000), author: %{email: "private@example.org"}}
      ]
    }

    headers = [{"x-github-delivery", "delivery-1"}]
    first = git(token, "github", "push", push, headers)
    assert first.status == 200
    assert git(token, "github", "push", push, headers).resp_body == first.resp_body
    assert git(token, "github", "push", %{push | ref: "other"}, headers).status == 400

    assert [%{content: "`org/game` · push aaaaaaaa · `refs/heads/main`"}] =
             history(ctx, ctx.public)
  end

  test "GitLab, Forgejo и Gitea, одинаковые ID у разных сервисов", ctx do
    %{token: token} = create(ctx)

    mr = %{
      project: %{path_with_namespace: "org/game"},
      object_attributes: %{iid: 3, title: "UI", action: "open"}
    }

    headers = [{"webhook-id", "same"}]
    assert git(token, "gitlab", "Merge Request Hook", mr, headers).status == 200
    assert git(token, "gitlab", "Merge Request Hook", mr, headers).status == 200

    data = %{
      repository: %{full_name: "org/game"},
      action: "opened",
      issue: %{number: 7, title: "Fix`\n@everyone"}
    }

    assert git(token, "forgejo", "issues", data, [{"x-forgejo-delivery", "same"}]).status == 200
    release = %{repository: data.repository, action: "published", release: %{tag_name: "v1"}}
    assert git(token, "gitea", "release", release, [{"x-gitea-delivery", "same"}]).status == 200
    messages = history(ctx, ctx.public)
    refute Enum.any?(messages, & &1.mention_everyone)

    assert Enum.sort(Enum.map(messages, & &1.content)) == [
             "`org/game` · Issue #7 opened · `Fix @everyone`",
             "`org/game` · MR !3 open · `UI`",
             "`org/game` · Release published · `v1`"
           ]
  end

  test "нет перехода к content, повреждённые и неподдерживаемые события", ctx do
    %{token: token} = create(ctx)
    assert send_hook(token, %{content: "oops"}, "/github").status == 400
    assert git(token, "gitlab", "Issue Hook", %{object_attributes: []}).status == 400
    assert git(token, "github", "issues", %{issue: "bad"}).status == 400
    assert git(token, "github", "push", %{ref: "main", after: nil}).status == 400
    assert git(token, "gitea", "push", %{body: String.duplicate("x", 270_000)}).status == 413
    assert git(token, "forgejo", "fork", %{content: "oops"}).status == 204
    assert history(ctx, ctx.public) == []
  end

  test "слияние PR, удаление тега и релиз GitLab, повтор со старым GitLab", ctx do
    %{token: token} = create(ctx)

    pr = %{
      repository: %{full_name: "a/b"},
      action: "closed",
      number: 2,
      pull_request: %{merged: true, title: "Test"}
    }

    assert git(token, "github", "pull_request", pr).status == 200
    project = %{path_with_namespace: "a/b"}
    tag = %{project: project, ref: "refs/tags/beta", after: String.duplicate("0", 40)}
    assert git(token, "gitlab", "Tag Push Hook", tag).status == 200
    release = %{project: project, action: "create", tag: "v1"}

    for _ <- 1..2 do
      assert git(token, "gitlab", "Release Hook", release, [{"idempotency-key", "retry"}]).status ==
               200
    end

    assert Enum.sort(Enum.map(history(ctx, ctx.public), & &1.content)) == [
             "`a/b` · PR #2 merged · `Test`",
             "`a/b` · Release create · `v1`",
             "`a/b` · deleted · `refs/tags/beta`"
           ]
  end

  defmodule MediaNode do
    import Phoenix.ConnTest, only: []
    use Plug.Router
    plug :match
    plug :dispatch

    put "/v1/ns/:ns/blob" do
      {:ok, bytes, conn} = read_body(conn)
      [_] = get_req_header(conn, "authorization")
      reply(conn, %{blake3: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)})
    end

    post "/v1/ns/:ns/previews" do
      {:ok, body, conn} = read_body(conn)
      %{"url" => "https://example.org/icon.png"} = Jason.decode!(body)
      reply(conn, %{type: "image", image: %{blake3: String.duplicate("c", 64)}})
    end

    post "/v1/ns/:ns/blob/:hex/ref" do
      reply(conn, %{mime: "image/png", size: 12, meta: %{width: 48, height: 48}})
    end

    defp reply(conn, body),
      do: conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(body))
  end

  defp node_for_media do
    {:ok, server} = Bandit.start_link(plug: MediaNode, port: 0, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    old = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")
    on_exit(fn -> Application.put_env(:kitsulan, :files_url, old) end)
  end

  defp multipart(token, payload, bytes) do
    body =
      "--kit\r\nContent-Disposition: form-data; name=\"payload_json\"\r\n\r\n" <>
        Jason.encode!(payload) <>
        "\r\n--kit\r\nContent-Disposition: form-data; name=\"files[0]\"; filename=\"a.png\"\r\nContent-Type: image/png\r\n\r\n" <>
        bytes <> "\r\n--kit--\r\n"

    build_conn()
    |> put_req_header("content-type", "multipart/form-data; boundary=kit")
    |> put_req_header("idempotency-key", "retry")
    |> post("/webhooks/" <> token <> "?wait=true", body)
  end

  test "multipart, привязка картинки, внешний значок, идемпотентность и освобождение", ctx do
    node_for_media()
    %{token: token} = create(ctx)
    bytes = :binary.copy(<<0, 1, 2>>, 150_000)
    icon = "https://example.org/icon.png"

    payload = %{
      attachments: [%{id: 0, description: "map"}],
      embeds: [
        %{
          title: "Game",
          description: "Start",
          color: 0xFF2255,
          url: "https://example.org/",
          author: %{name: "Bot", icon_url: icon, url: "https://example.org/user"},
          image: %{url: "attachment://a.png"},
          thumbnail: %{url: icon},
          footer: %{text: "Ready", icon_url: icon},
          timestamp: "2026-12-15T10:00:00Z",
          fields: [%{name: "Score", value: "2", inline: true}]
        }
      ]
    }

    first = multipart(token, payload, bytes)
    assert first.status == 200
    assert multipart(token, payload, bytes).resp_body == first.resp_body
    assert multipart(token, payload, "other").status == 400
    assert [message] = history(ctx, ctx.public)
    assert [%{file_name: "a.png", description: "map", blake3: hash}] = message.attachments
    assert hash == :crypto.hash(:sha256, bytes)
    assert [card] = message.embeds
    assert card.rich and card.title == "Game" and card.color == 0xFF2255
    assert card.image.blake3 == hash
    assert card.author_icon.blake3 == card.footer_icon.blake3 and card.thumbnail.width == 48
    assert [%{inline: true, value: "2"}] = card.fields
    assert [[10]] = Repo.query!("SELECT count(*) FROM file_releases").rows

    Repo.query!(
      "SELECT release_embed_images(embeds) FROM messages WHERE channel_id=$1 AND id=$2",
      [ctx.public, message.message_id]
    )

    assert [[14]] = Repo.query!("SELECT count(*) FROM file_releases").rows
  end

  test "карточка без текста, запрет опасных адресов и проверка лимитов", ctx do
    %{token: token} = create(ctx)

    assert send_hook(token, %{
             embeds: [%{title: "Build", image: %{url: "https://example.org/test.png"}}]
           }).status == 204

    assert [%{embeds: [%{rich: true, title: "Build", image: nil}]}] = history(ctx, ctx.public)

    for card <- [
          %{},
          %{footer: []},
          %{url: "javascript:alert(1)"},
          %{title: "x", image: %{url: "file:///x"}},
          %{color: -1},
          %{title: String.duplicate("a", 257)},
          %{fields: [%{value: "missing"}]}
        ] do
      assert send_hook(token, %{content: "test", embeds: [card]}).status == 400
    end

    assert send_hook(token, %{
             embeds: List.duplicate(%{description: String.duplicate("x", 3100)}, 2)
           }).status == 400

    assert send_hook(token, %{embeds: List.duplicate(%{title: "x"}, 11)}).status == 400
  end

  test "закреп, снятие и удаление сообщения после отзыва вебхука", ctx do
    %{token: token, webhook: %{webhook_id: hook}} = create(ctx)
    assert send_hook(token, %{embeds: [%{title: "Match"}]}).status == 204
    [%{message_id: id}] = history(ctx, ctx.public)

    assert {:ok, _} =
             rpc(ctx, "DeleteIncomingWebhook", %G.DeleteIncomingWebhookRequest{
               channel_id: ctx.public,
               webhook_id: hook
             })

    for {name, req} <- [
          {"PinMessage", %M.PinMessageRequest{channel_id: ctx.public, message_id: id}},
          {"UnpinMessage", %M.UnpinMessageRequest{channel_id: ctx.public, message_id: id}},
          {"DeleteMessages", %M.DeleteMessagesRequest{channel_id: ctx.public, message_ids: [id]}}
        ] do
      assert {:ok, _} =
               call(ctx.conn, "kitsulan.message.v1.MessageService", name, req, token: ctx.owner)
    end

    assert [] == history(ctx, ctx.public)
    {:ok, log} = rpc(ctx, "ListAuditLog", %G.ListAuditLogRequest{guild_id: ctx.guild_id})
    entries = Enum.take(log.entries, 3)

    assert Enum.map(entries, & &1.action) == [
             :AUDIT_ACTION_MESSAGE_DELETE,
             :AUDIT_ACTION_MESSAGE_UNPIN,
             :AUDIT_ACTION_MESSAGE_PIN
           ]

    assert Enum.all?(
             entries,
             &(&1.target_id == hook and &1.target_name == "CI" and &1.options.incoming_webhook)
           )
  end

  test "общий список учитывает право сообщества, видимость и запреты канала", ctx do
    alias Kitsulan.Guilds.Permissions
    %{webhook: visible} = create(ctx)
    %{webhook: hidden} = create(%{ctx | public: ctx.secret})
    request = %G.ListIncomingWebhooksRequest{guild_id: ctx.guild_id}
    list = fn token -> rpc(%{ctx | owner: token}, "ListIncomingWebhooks", request) end
    assert {:ok, %{webhooks: all}} = list.(ctx.owner)
    assert MapSet.new(all) == MapSet.new([visible, hidden])
    assert visible.channel_id == ctx.public
    assert {:error, "permission_denied", _, _} = list.(ctx.user)

    assert {:error, "invalid_argument", _, _} =
             rpc(ctx, "ListIncomingWebhooks", %{request | channel_id: ctx.public})

    assert {:ok, _} =
             rpc(ctx, "UpdateRole", %G.UpdateRoleRequest{
               guild_id: ctx.guild_id,
               role_id: ctx.guild_id,
               permissions:
                 Bitwise.bor(Permissions.default_everyone(), Permissions.mask([:manage_webhooks]))
             })

    assert {:ok, %{webhooks: [^visible]}} = list.(ctx.user)

    assert {:ok, _} =
             rpc(ctx, "SetPermissionOverwrite", %G.SetPermissionOverwriteRequest{
               guild_id: ctx.guild_id,
               channel_id: ctx.public,
               overwrite: %G.PermissionOverwrite{
                 target: :OVERWRITE_TARGET_ROLE,
                 target_id: ctx.guild_id,
                 deny: Permissions.mask([:manage_webhooks])
               }
             })

    assert {:ok, %{webhooks: []}} = list.(ctx.user)
  end

  test "поиск различает вебхук и человека после отзыва, исключения и недоступный канал", ctx do
    %{token: token, webhook: hook} = create(ctx)
    %{token: hidden} = create(%{ctx | public: ctx.secret})
    say(ctx.conn, ctx.owner, ctx.public, "Lobby user")
    assert send_hook(token, %{content: "Lobby webhook"}).status == 204
    assert send_hook(hidden, %{content: "Lobby secret"}).status == 204

    assert {:ok, _} =
             rpc(ctx, "DeleteIncomingWebhook", %G.DeleteIncomingWebhookRequest{
               channel_id: ctx.public,
               webhook_id: hook.webhook_id
             })

    find = fn opts ->
      r =
        struct(%M.SearchMessagesRequest{scope: :SEARCH_SCOPE_GUILD, guild_id: ctx.guild_id}, opts)

      {:ok, result} =
        call(ctx.conn, "kitsulan.message.v1.MessageService", "SearchMessages", r, token: ctx.user)

      assert result.total == length(result.messages)
      Enum.sort(Enum.map(result.messages, & &1.content))
    end

    human = :SEARCH_AUTHOR_TYPE_USER
    bot = :SEARCH_AUTHOR_TYPE_BOT
    webhook = :SEARCH_AUTHOR_TYPE_WEBHOOK
    assert find.(author_types: [webhook], text: "Lobby") == ["Lobby webhook"]
    assert find.(author_types: [human]) == ["Lobby user"]
    assert find.(author_types: [bot]) == []
    assert find.(author_types: [bot, webhook, human]) == ["Lobby user", "Lobby webhook"]
    assert find.(exclude_author_types: [webhook]) == ["Lobby user"]
    assert find.(exclude_author_types: [human]) == ["Lobby webhook"]
    assert find.(author_types: [webhook], exclude_author_types: [webhook]) == []
    assert find.(exclude_author_ids: [ctx.owner_id]) == ["Lobby webhook"]
  end

  defp history(ctx, channel) do
    {:ok, resp} =
      call(
        ctx.conn,
        "kitsulan.message.v1.MessageService",
        "GetHistory",
        %M.GetHistoryRequest{channel_id: channel},
        token: ctx.user
      )

    resp.messages
  end

  test "права и одноразовый показ секрета, смена имени, отзыв и история", ctx do
    request = %G.CreateIncomingWebhookRequest{channel_id: ctx.public, name: "CI"}

    assert {:error, "permission_denied", _, _} =
             rpc(%{ctx | owner: ctx.user}, "CreateIncomingWebhook", request)

    assert {:error, _, _, _} = rpc(ctx, "CreateIncomingWebhook", %{request | name: " "})
    %{token: token, webhook: %{webhook_id: id} = hook} = create(ctx)

    assert {:ok, %{webhooks: [^hook]}} =
             rpc(ctx, "ListIncomingWebhooks", %G.ListIncomingWebhooksRequest{
               channel_id: ctx.public
             })

    assert %{rows: [[hash]]} =
             Repo.query!("SELECT digest FROM incoming_webhooks WHERE id=$1", [id])

    assert hash == Kitsulan.Secret.hash(token)
    assert {:error, _} = ShortLinks.check_target({:path, "/webhooks/" <> token})

    assert {:error, _} =
             ShortLinks.check_target({:url, "https://localhost/webhooks/" <> token <> "/slack"})

    assert send_hook(token, %{content: "first @everyone", username: "admin"}).status == 204

    assert {:ok, _} =
             rpc(ctx, "RenameIncomingWebhook", %G.RenameIncomingWebhookRequest{
               channel_id: ctx.public,
               webhook_id: id,
               name: "Build"
             })

    assert {:ok, %{token: rotated}} =
             rpc(ctx, "RotateIncomingWebhook", %G.RotateIncomingWebhookRequest{
               channel_id: ctx.public,
               webhook_id: id
             })

    assert send_hook(token, %{content: "gone"}).status == 404
    assert send_hook(rotated, %{text: "second"}, "/slack").resp_body == "ok"
    req = %G.DeleteIncomingWebhookRequest{channel_id: ctx.public, webhook_id: id}
    assert {:error, _, _, _} = rpc(ctx, "DeleteIncomingWebhook", %{req | channel_id: ctx.secret})
    assert {:ok, _} = rpc(ctx, "DeleteIncomingWebhook", req)
    assert send_hook(rotated, %{content: "gone"}).status == 404
    {:ok, log} = rpc(ctx, "ListAuditLog", %G.ListAuditLogRequest{guild_id: ctx.guild_id})

    assert [deleted, rotated_entry, renamed, created] =
             Enum.filter(log.entries, &(&1.target_id == id))

    assert Enum.all?([deleted, rotated_entry, renamed, created], & &1.options.incoming_webhook)
    assert rotated_entry.options.webhook_url_rotated
    refute renamed.options.webhook_url_rotated
    assert [%{key: "name", old_json: ~s("CI"), new_json: ~s("Build")}] = renamed.changes
    refute String.contains?(inspect(log), [token, rotated])
    messages = history(ctx, ctx.public)

    assert Enum.any?(
             messages,
             &(&1.webhook_id == id and &1.webhook_name == "CI" and not &1.mention_everyone)
           )

    assert Enum.any?(
             messages,
             &(&1.webhook_id == id and &1.webhook_name == "Build" and &1.content == "second")
           )
  end

  test "публичная ветка, запрет приватной, идемпотентность и проверка тела", ctx do
    %{token: token} = create(ctx)

    make = fn kind ->
      {:ok, %{thread: thread}} =
        call(
          ctx.conn,
          "kitsulan.thread.v1.ThreadService",
          "CreateThread",
          %T.CreateThreadRequest{channel_id: ctx.public, name: "branch", kind: kind},
          token: ctx.owner
        )

      thread.thread_id
    end

    thread = make.(:THREAD_KIND_PUBLIC)
    private = make.(:THREAD_KIND_PRIVATE)
    body = %{content: "build"}
    assert send_hook(token, body, "?thread_id=#{private}").status == 404
    assert send_hook(token, body, "?thread_id=#{ctx.secret}").status == 404
    assert send_hook(token, %{content: " "}).status == 400
    assert send_hook(token, %{text: "wrong"}).status == 400
    suffix = "?thread_id=#{thread}&wait=true"
    first = send_hook(token, body, suffix, "1")
    assert first.status == 200
    assert first.request_path == "/webhooks/-"
    assert send_hook(token, body, suffix, "1").resp_body == first.resp_body
    assert send_hook(token, %{content: "different"}, suffix, "1").status == 400
    assert Enum.count(history(ctx, thread), &(&1.content == "build")) == 1
  end

  test "новостной канал, доставка через шлюз и запрет после блокировки или архива", ctx do
    {:ok, _} =
      rpc(ctx, "UpdateChannel", %G.UpdateChannelRequest{
        guild_id: ctx.guild_id,
        channel_id: ctx.public,
        kind: :CHANNEL_KIND_NEWS
      })

    %{token: token, webhook: hook} = create(ctx)
    {client, _, _} = sync(ctx.port, ctx.user)
    assert send_hook(token, %{content: "news"}).status == 204
    {client, %{kind: {:event, %{kind: {:message_created, event}}}}} = next_event(client)
    assert event.message.webhook_id == hook.webhook_id
    assert event.message.webhook_name == "CI"
    KitsulanWeb.GatewayClient.close(client)

    service = "kitsulan.thread.v1.ThreadService"

    {:ok, %{thread: thread}} =
      call(
        ctx.conn,
        service,
        "CreateThread",
        %T.CreateThreadRequest{channel_id: ctx.public, name: "news"},
        token: ctx.owner
      )

    suffix = "?thread_id=#{thread.thread_id}"
    assert send_hook(token, %{content: "open"}, suffix).status == 204

    for change <- [%{locked: true}, %{locked: false, archived: true}] do
      request = struct(%T.UpdateThreadRequest{thread_id: thread.thread_id}, change)
      assert {:ok, _} = call(ctx.conn, service, "UpdateThread", request, token: ctx.owner)
      assert send_hook(token, %{content: "closed"}, suffix).status == 404
    end
  end

  test "лимит, журнал без секретов и удаление канала", ctx do
    first = create(ctx)
    for _ <- 2..15, do: create(ctx)
    req = %G.CreateIncomingWebhookRequest{channel_id: ctx.public, name: "extra"}
    assert {:error, "invalid_argument", _, _} = rpc(ctx, "CreateIncomingWebhook", req)

    assert {:error, "permission_denied", _, _} =
             rpc(
               %{ctx | owner: ctx.user},
               "RotateIncomingWebhook",
               %G.RotateIncomingWebhookRequest{
                 channel_id: ctx.public,
                 webhook_id: first.webhook.webhook_id
               }
             )

    {:ok, list} =
      rpc(ctx, "ListIncomingWebhooks", %G.ListIncomingWebhooksRequest{channel_id: ctx.public})

    assert length(list.webhooks) == 15

    %{rows: [[entry]]} =
      Repo.query!(
        "SELECT row_to_json(a)::text FROM audit_log a WHERE target_id=$1 AND kind='webhook.create'",
        [first.webhook.webhook_id]
      )

    refute String.contains?(entry, first.token)

    assert {:ok, _} =
             rpc(ctx, "DeleteChannel", %G.DeleteChannelRequest{
               guild_id: ctx.guild_id,
               channel_id: ctx.public
             })

    assert send_hook(first.token, %{content: "gone"}).status == 404
  end

  test "ограничение тела, токена и частоты", ctx do
    %{token: token} = create(ctx)
    assert send_hook(token, %{content: String.duplicate("x", 40_000)}).status == 413
    assert send_hook(token, %{content: "x"}, "", String.duplicate("k", 129)).status == 400
    assert send_hook(token <> "x", %{content: "x"}).status == 404
    for _ <- 1..5, do: assert(send_hook(token, %{content: "build"}).status == 204)
    limited = send_hook(token, %{content: "build"})
    assert limited.status == 429
    assert [_] = get_resp_header(limited, "retry-after")
  end

  @tag media_filter: :normal
  test "фильтр без ролей проверяет файл вебхука и все изображения карточки", ctx do
    node_for_media()
    %{token: token} = create(ctx)

    assert {:ok, _} =
             rpc(ctx, "UpdateGuild", %G.UpdateGuildRequest{
               guild_id: ctx.guild_id,
               explicit_content_filter: 1
             })

    url = "https://example.org/icon.png"

    payload = %{
      embeds: [
        %{
          title: "Test",
          author: %{name: "Author", icon_url: url},
          footer: %{text: "Footer", icon_url: url},
          thumbnail: %{url: url},
          image: %{url: "attachment://a.png"}
        }
      ]
    }

    assert multipart(token, payload, "data").status == 200
    assert [%{attachments: [file], embeds: [card]}] = history(ctx, ctx.public)

    for media <- [file, card.image, card.thumbnail, card.author_icon, card.footer_icon] do
      assert %{sensitive: true, media_check: "unverified"} = media
    end
  end
end
