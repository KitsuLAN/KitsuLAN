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
end
