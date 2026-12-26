defmodule KitsulanWeb.WebPushTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Push.{Web, Delivery}
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Repo
  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup do
    old = Web.config()

    config =
      Web.parse!(
        Jason.encode!(%{
          key: Base.encode64(:crypto.strong_rand_bytes(32)),
          subject: "mailto:test@example.org",
          unified_push_prefixes: ["https://push.example.org:8443/up/"]
        })
      )

    :persistent_term.put(Web, config)
    Application.put_env(:kitsulan, :web_push_http_options, adapter: __MODULE__)

    on_exit(fn ->
      :persistent_term.put(Web, old)
      Application.delete_env(:kitsulan, :web_push_http_options)
    end)

    {pub, private} = :crypto.generate_key(:ecdh, :secp256r1)

    sub = %Id.SetWebPushRequest{
      enabled: true,
      endpoint: "https://fcm.googleapis.com/fcm/send/random:test",
      auth: :crypto.strong_rand_bytes(16),
      p256dh: pub,
      application_server_key: config.public
    }

    %{sub: sub, private: private}
  end

  defp rpc(ctx, name, r),
    do: call(ctx.conn, "kitsulan.identity.v1.IdentityService", name, r, token: ctx.user)

  defp set(ctx, r), do: rpc(ctx, "SetWebPush", r)

  defp status(ctx) do
    {:ok, r} = rpc(ctx, "GetWebPush", %Id.GetWebPushRequest{})
    r
  end

  defp mention(ctx), do: say(ctx.conn, ctx.owner, ctx.public, "secret <@#{ctx.user_id}>")

  defp http(status), do: Process.put(:push_test_status, status)

  # Req.Plug снимает content-encoding ещё до передачи запроса в Plug.
  def run(req) do
    expected = if req.url.host == "fcm.googleapis.com", do: [], else: ["1"]
    assert Req.Request.get_header(req, "x-unifiedpush") == expected
    assert Req.Request.get_header(req, "content-encoding") == ["aes128gcm"]
    assert req.method == :post
    assert req.options.redirect == false
    send(self(), {:push, Req.Request.get_header(req, "authorization"), req.body})
    {req, Req.Response.new(status: Process.get(:push_test_status, 500), body: "")}
  end

  defp decode(
         ctx,
         <<salt::binary-size(16), 4096::32, 65, server::binary-size(65),
           cipher::binary-size(1024), tag::binary-size(16)>>
       ) do
    h = fn k, d -> :crypto.mac(:hmac, :sha256, k, d) end
    shared = :crypto.compute_key(:ecdh, server, ctx.private, :secp256r1)
    ikm = h.(h.(ctx.sub.auth, shared), "WebPush: info\0" <> ctx.sub.p256dh <> server <> <<1>>)
    prk = h.(salt, ikm)
    key = binary_part(h.(prk, "Content-Encoding: aes128gcm\x00\x01"), 0, 16)
    nonce = binary_part(h.(prk, "Content-Encoding: nonce\x00\x01"), 0, 12)
    text = :crypto.crypto_one_time_aead(:aes_128_gcm, key, nonce, cipher, "", tag, false)
    text |> String.trim_trailing(<<0>>) |> String.trim_trailing(<<2>>) |> Jason.decode!()
  end

  defp privacy(ctx, level),
    do: rpc(ctx, "SetNotificationPrivacy", %Id.SetNotificationPrivacyRequest{level: level})

  defp marked(ctx, channel, forward \\ nil) do
    alias Kitsulan.Message.V1, as: M

    request =
      if forward do
        %M.SendMessageRequest{
          channel_id: channel,
          forward: %M.ForwardRef{channel_id: forward.channel_id, message_id: forward.message_id}
        }
      else
        %M.SendMessageRequest{
          channel_id: channel,
          content: "private secret <@#{ctx.user_id}>",
          notification_nsfw: true
        }
      end

    assert {:ok, %{message: %{notification_nsfw: true} = message}} =
             call(ctx.conn, "kitsulan.message.v1.MessageService", "SendMessage", request,
               token: ctx.owner
             )

    assert {:ok, %{notification_nsfw: true}} =
             Kitsulan.Messages.Store.fetch(channel, message.message_id)

    message
  end

  defp received(ctx) do
    assert_received {:push, _, body}
    decode(ctx, body)
  end

  test "уровень на устройстве работает без подписки и понижается для уже поставленного в очередь",
       ctx do
    assert status(ctx).level == :NOTIFICATION_PREVIEW_HIDDEN
    assert {:error, "invalid_argument", _, _} = privacy(ctx, :NOTIFICATION_PREVIEW_UNSPECIFIED)
    assert {:ok, _} = privacy(ctx, :NOTIFICATION_PREVIEW_SENDER)
    assert status(ctx).level == :NOTIFICATION_PREVIEW_SENDER
    assert {:ok, _} = set(ctx, %{ctx.sub | preview: true})
    assert status(ctx).level == :NOTIFICATION_PREVIEW_TEXT
    http(201)
    mention(ctx)
    assert {:ok, _} = privacy(ctx, :NOTIFICATION_PREVIEW_HIDDEN)
    assert Delivery.drain() == 1
    assert received(ctx) == %{"kitsulan" => 1}
    assert {:ok, _} = privacy(ctx, :NOTIFICATION_PREVIEW_TEXT)
    say(ctx.conn, ctx.owner, ctx.public, "||hidden|| <@#{ctx.user_id}>")
    assert Delivery.drain() == 1
    assert received(ctx) == %{"kitsulan" => 1}
  end

  test "два устройства, Web Push и UnifiedPush, отметка NSFW и две пересылки в ЛС", ctx do
    http(201)

    {:ok, %{session: session}} =
      call(ctx.conn, "kitsulan.identity.v1.IdentityService", "Login", %Id.LoginRequest{
        username: "fox",
        password: "пароль-лисы"
      })

    other = %{ctx | user: session.token}
    assert {:ok, _} = set(ctx, %{ctx.sub | level: :NOTIFICATION_PREVIEW_TEXT})
    check = begin_check(other, %{unified(other) | level: :NOTIFICATION_PREVIEW_SENDER})

    assert {:error, "invalid_argument", _, _} =
             set(other, %{check | level: :NOTIFICATION_PREVIEW_TEXT})

    assert {:ok, _} = set(other, check)
    assert status(other).level == :NOTIFICATION_PREVIEW_SENDER
    assert status(ctx).level == :NOTIFICATION_PREVIEW_TEXT
    mention(ctx)
    assert Delivery.drain() == 2
    data = [received(ctx), received(ctx)]
    assert [full] = Enum.filter(data, &Map.has_key?(&1, "body"))
    assert full["body"] =~ "secret"
    sender = %{"kitsulan" => 1, "author" => full["author"], "sender_only" => true}
    assert is_binary(full["author"])
    assert sender in data
    first = marked(ctx, ctx.public)
    assert Delivery.drain() == 2
    assert [received(ctx), received(ctx)] == [sender, sender]

    {:ok, %{channel: dm}} =
      call(
        ctx.conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %Kitsulan.Direct.V1.OpenDirectChannelRequest{user_id: ctx.owner_id},
        token: ctx.user
      )

    assert {:ok, _} = privacy(ctx, :NOTIFICATION_PREVIEW_HIDDEN)
    assert {:ok, _} = privacy(other, :NOTIFICATION_PREVIEW_TEXT)
    second = marked(ctx, dm.channel_id, first)
    assert Delivery.drain() == 2
    assert Enum.sort([received(ctx), received(ctx)]) == Enum.sort([sender, %{"kitsulan" => 1}])
    marked(ctx, dm.channel_id, second)
    assert Delivery.drain() == 2
    assert Enum.sort([received(ctx), received(ctx)]) == Enum.sort([sender, %{"kitsulan" => 1}])
    marked(ctx, dm.channel_id)
    assert Delivery.drain() == 2
    assert Enum.sort([received(ctx), received(ctx)]) == Enum.sort([sender, %{"kitsulan" => 1}])
  end

  test "подписка устройства, закрытое хранение и отзыв", ctx do
    refute status(ctx).subscribed

    for url <- [
          "http://fcm.googleapis.com/fcm/send/x",
          "https://127.0.0.1/fcm/send/secret",
          "https://fcm.googleapis.com@local.test/send",
          "https://fcm.googleapis.com:444/send",
          "https://fcm.googleapis.com.evil.test/send"
        ] do
      assert {:error, "invalid_argument", _, _} = set(ctx, %{ctx.sub | endpoint: url})
    end

    assert {:error, "invalid_argument", _, _} = set(ctx, %{ctx.sub | p256dh: <<4, 0::512>>})
    assert {:ok, _} = set(ctx, ctx.sub)
    assert status(ctx).subscribed
    refute status(%{ctx | user: ctx.owner}).subscribed
    [[sealed]] = Repo.query!("SELECT sealed FROM web_push_subscriptions").rows
    refute sealed =~ ctx.sub.endpoint
    refute sealed =~ ctx.sub.auth
    mention(ctx)
    assert {:ok, _} = rpc(ctx, "Logout", %Id.LogoutRequest{})
    assert [[0]] = Repo.query!("SELECT count(*) FROM web_push_subscriptions").rows
    assert 0 == Delivery.drain()
  end

  test "только включённое упоминание при ответе даёт push, в том числе при явном повторе", ctx do
    http(201)
    {:ok, _} = set(ctx, ctx.sub)
    original = say(ctx.conn, ctx.user, ctx.public, "Вопрос").message.message_id

    for {enabled, text, count} <- [
          {false, "Ответ", 0},
          {true, "Ответ", 1},
          {true, "<@#{ctx.user_id}>", 1}
        ] do
      request = %Kitsulan.Message.V1.SendMessageRequest{
        channel_id: ctx.public,
        reply_to_id: original,
        content: text,
        mention_reply_author: enabled
      }

      assert {:ok, _} =
               call(ctx.conn, "kitsulan.message.v1.MessageService", "SendMessage", request,
                 token: ctx.owner
               )

      assert Delivery.drain() == count

      if count == 1 do
        assert_received {:push, _, body}
        assert decode(ctx, body) == %{"kitsulan" => 1}
      end

      refute_received {:push, _, _}
    end
  end

  test "упоминание, VAPID, шифрование, явный предпросмотр", ctx do
    http(201)
    {:ok, _} = set(ctx, ctx.sub)
    say(ctx.conn, ctx.owner, ctx.public, "ordinary")
    assert Delivery.drain() == 0
    mention(ctx)
    assert Delivery.drain() == 1
    assert_received {:push, ["vapid t=" <> header], body}
    [token, key] = String.split(header, ", k=")
    assert Base.url_decode64!(key, padding: false) == ctx.sub.application_server_key

    {true, %{fields: claims}, _} =
      JOSE.JWT.verify_strict(JOSE.JWK.to_public(Web.config().signer), ["ES256"], token)

    assert claims["aud"] == "https://fcm.googleapis.com"
    assert decode(ctx, body) == %{"kitsulan" => 1}
    {:ok, _} = set(ctx, %{ctx.sub | preview: true})
    mention(ctx)
    assert Delivery.drain() == 1
    assert_received {:push, _, preview}
    assert decode(ctx, preview)["body"] =~ "secret"
    mention(ctx)
    Repo.query!("UPDATE guilds SET content_warning=true WHERE id=$1", [ctx.guild_id])
    assert Delivery.drain() == 1
    assert_received {:push, _, hidden}
    assert decode(ctx, hidden) == %{"kitsulan" => 1}
  end

  test "групповые ЛС отправляют push без упоминания, учитывают тишину и исключение", ctx do
    {:ok, _} = set(ctx, ctx.sub)
    http(201)
    id = Kitsulan.Snowflake.next_id()
    Kitsulan.Messages.Stream.insert!(id, :direct)
    Repo.insert_all("direct_groups", [%{id: id, owner_id: ctx.owner_id}])

    Repo.insert_all(
      "direct_group_members",
      for(
        uid <- [ctx.owner_id, ctx.user_id],
        do: %{channel_id: id, user_id: uid, history_floor: 1}
      )
    )

    say(ctx.conn, ctx.owner, id, "group")
    assert Delivery.drain() == 1
    assert_received {:push, _, _}

    mute = fn muted ->
      call(
        ctx.conn,
        "kitsulan.settings.v1.SettingsService",
        "SetNotificationSettings",
        %Kitsulan.Settings.V1.SetNotificationSettingsRequest{
          channel_id: id,
          muted: muted,
          issued_at_ms: System.os_time(:millisecond)
        },
        token: ctx.user
      )
    end

    assert {:ok, _} = mute.(true)
    say(ctx.conn, ctx.owner, id, "quiet <@#{ctx.user_id}>")
    assert Delivery.drain() == 1
    refute_received {:push, _, _}
    assert {:ok, _} = mute.(false)
    say(ctx.conn, ctx.owner, id, "pending")
    assert [[1]] = Repo.query!("SELECT count(*) FROM web_push_jobs").rows
    assert {:ok, _} = Kitsulan.Direct.Groups.change(ctx.owner_id, id, {:remove_user, ctx.user_id})
    assert Delivery.drain() == 0
    refute_received {:push, _, _}
    assert {:error, "not_found", _, _} = mute.(true)
  end

  test "ЛС, повтор после сбоя, удаление недействительной подписки", ctx do
    {:ok, _} = set(ctx, ctx.sub)

    {:ok, %{channel: dm}} =
      call(
        ctx.conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %Kitsulan.Direct.V1.OpenDirectChannelRequest{user_id: ctx.owner_id},
        token: ctx.user
      )

    say(ctx.conn, ctx.owner, dm.channel_id, "private")
    http(503)
    assert Delivery.drain() == 1
    assert_received {:push, _, _}
    assert Delivery.drain() == 0
    assert [[1]] = Repo.query!("SELECT attempts FROM web_push_jobs").rows
    http(410)
    Repo.query!("UPDATE web_push_jobs SET due=now()")
    assert Delivery.drain() == 1
    refute status(ctx).subscribed
  end

  test "подключённое устройство и статус не беспокоить", ctx do
    http(201)
    {:ok, _} = set(ctx, ctx.sub)
    :ok = Kitsulan.Presence.set(ctx.user_id, self(), :online)
    mention(ctx)
    assert Delivery.drain() == 1
    refute_received {:push, _, _}
    Kitsulan.Presence.disconnect(ctx.user_id, self())

    {:ok, _} =
      call(
        ctx.conn,
        "kitsulan.settings.v1.SettingsService",
        "SetUserSettings",
        %Kitsulan.Settings.V1.SetUserSettingsRequest{
          status: :STATUS_CHOICE_DO_NOT_DISTURB,
          issued_at_ms: System.os_time(:millisecond)
        },
        token: ctx.user
      )

    mention(ctx)
    assert Delivery.drain() == 1
    refute_received {:push, _, _}
  end

  test "push наследует ближайший уровень, учитывает заглушение и не зависит от индикаторов",
       ctx do
    http(201)
    {:ok, _} = set(ctx, ctx.sub)

    create = fn kind, name, parent ->
      req = %Kitsulan.Guild.V1.CreateChannelRequest{
        guild_id: ctx.guild_id,
        kind: kind,
        name: name,
        parent_id: parent
      }

      {:ok, %{channel: channel}} =
        call(ctx.conn, "kitsulan.guild.v1.GuildService", "CreateChannel", req, token: ctx.owner)

      channel.channel_id
    end

    category = create.(:CHANNEL_KIND_CATEGORY, "уведомления", 0)
    channel = create.(:CHANNEL_KIND_TEXT, "доставка", category)
    ctx = %{ctx | public: channel}

    change = fn id, level, muted ->
      req = %Kitsulan.Settings.V1.SetNotificationSettingsRequest{
        guild_id: ctx.guild_id,
        channel_id: id,
        level: level,
        muted: muted,
        unread_badges: :NOTIFICATION_LEVEL_NONE
      }

      {:ok, %{applied: true}} =
        call(ctx.conn, "kitsulan.settings.v1.SettingsService", "SetNotificationSettings", req,
          token: ctx.user
        )

      mention(ctx)
      assert Delivery.drain() == 1
    end

    update = %Kitsulan.Guild.V1.UpdateGuildRequest{
      guild_id: ctx.guild_id,
      default_notification_level: :NOTIFICATION_LEVEL_NONE
    }

    assert {:ok, _} =
             call(ctx.conn, "kitsulan.guild.v1.GuildService", "UpdateGuild", update,
               token: ctx.owner
             )

    change.(0, :NOTIFICATION_LEVEL_UNSPECIFIED, false)
    refute_received {:push, _, _}
    change.(0, :NOTIFICATION_LEVEL_ALL, false)
    assert_received {:push, _, _}
    change.(0, :NOTIFICATION_LEVEL_NONE, false)
    refute_received {:push, _, _}
    change.(category, :NOTIFICATION_LEVEL_MENTIONS, false)
    assert_received {:push, _, _}
    change.(channel, :NOTIFICATION_LEVEL_NONE, false)
    refute_received {:push, _, _}
    change.(channel, :NOTIFICATION_LEVEL_UNSPECIFIED, false)
    assert_received {:push, _, _}
    change.(category, :NOTIFICATION_LEVEL_ALL, true)
    refute_received {:push, _, _}
    change.(channel, :NOTIFICATION_LEVEL_ALL, false)
    refute_received {:push, _, _}
  end

  test "заглушённое, уже прочитанное и отменённая подписка", ctx do
    http(201)
    {:ok, _} = set(ctx, ctx.sub)
    id = mention(ctx).message.message_id
    Kitsulan.Messages.ack_read(ctx.guild_id, ctx.user_id, ctx.public, id)
    assert Delivery.drain() == 1
    refute_received {:push, _, _}

    mention(ctx)

    {:ok, _} =
      call(
        ctx.conn,
        "kitsulan.settings.v1.SettingsService",
        "SetNotificationSettings",
        %Kitsulan.Settings.V1.SetNotificationSettingsRequest{
          guild_id: ctx.guild_id,
          muted: true,
          issued_at_ms: System.os_time(:millisecond)
        },
        token: ctx.user
      )

    assert Delivery.drain() == 1
    refute_received {:push, _, _}
    mention(ctx)
    {:ok, _} = set(ctx, %Id.SetWebPushRequest{})
    assert Delivery.drain() == 0
  end

  defp unified(ctx) do
    %{ctx.sub | unified_push: true, endpoint: "https://push.example.org:8443/up/test-token"}
  end

  defp begin_check(ctx, sub) do
    assert {:ok, %{confirmation_required: true}} = set(ctx, sub)
    assert_received {:push, ["vapid t=" <> header], body}
    [token, _] = String.split(header, ", k=")

    {true, %{fields: claims}, _} =
      JOSE.JWT.verify_strict(JOSE.JWK.to_public(Web.config().signer), ["ES256"], token)

    assert claims["aud"] == "https://push.example.org:8443"
    %{"unified_push_challenge" => code} = decode(ctx, body)
    assert byte_size(code) == 43
    %{sub | challenge: code}
  end

  test "UnifiedPush: проверка маршрута, привязка к сессии, согласие и отзыв службы", ctx do
    assert status(ctx).unified_push_available
    http(202)
    sub = unified(ctx)
    assert {:error, "invalid_argument", _, _} = set(ctx, %{sub | unified_push: false})
    confirmed = begin_check(ctx, sub)
    refute status(ctx).subscribed
    mention(ctx)
    assert 0 == Delivery.drain()

    assert {:error, "invalid_argument", _, _} = set(%{ctx | user: ctx.owner}, confirmed)
    assert {:error, "invalid_argument", _, _} = set(ctx, %{confirmed | preview: true})

    assert {:error, "invalid_argument", _, _} =
             set(ctx, %{confirmed | endpoint: sub.endpoint <> "x"})

    assert {:error, "invalid_argument", _, _} =
             set(ctx, %{confirmed | auth: :crypto.strong_rand_bytes(16)})

    assert {:ok, %{confirmation_required: false}} = set(ctx, confirmed)
    assert {:error, "invalid_argument", _, _} = set(ctx, confirmed)
    assert status(ctx).endpoint_digest == :crypto.hash(:sha256, sub.endpoint)
    mention(ctx)
    assert 1 == Delivery.drain()
    assert_received {:push, _, body}
    assert decode(ctx, body) == %{"kitsulan" => 1}

    mention(ctx)
    :persistent_term.put(Web, %{Web.config() | unified: []})
    refute status(ctx).unified_push_available
    assert 1 == Delivery.drain()
    refute_received {:push, _, _}
    assert {:ok, _} = set(ctx, %Id.SetWebPushRequest{})
    refute status(ctx).subscribed
  end

  test "UnifiedPush: новый код отменяет прежний, истечение и отписка", ctx do
    http(201)
    sub = unified(ctx)
    {:ok, _} = set(ctx, ctx.sub)
    first = begin_check(ctx, sub)
    next = begin_check(ctx, sub)
    assert {:error, "invalid_argument", _, _} = set(ctx, first)
    Repo.query!("UPDATE unified_push_challenges SET expires=now()")
    assert {:error, "invalid_argument", _, _} = set(ctx, next)
    assert status(ctx).endpoint_digest == :crypto.hash(:sha256, ctx.sub.endpoint)
    last = begin_check(ctx, sub)
    {:ok, _} = set(ctx, %Id.SetWebPushRequest{})
    assert {:error, "invalid_argument", _, _} = set(ctx, last)
    refute status(ctx).subscribed
  end

  test "UnifiedPush: ошибка доставки проверки и запрет переадресации", ctx do
    http(302)
    assert {:error, "unavailable", _, _} = set(ctx, unified(ctx))
    assert_received {:push, _, _}
    refute status(ctx).subscribed
    assert [[0]] == Repo.query!("SELECT count(*) FROM unified_push_challenges").rows
  end

  test "UnifiedPush: явный префикс, без произвольного пути", ctx do
    sub = unified(ctx)

    assert Web.unified_origin(Web.config(), sub.endpoint <> "?up=1") ==
             "https://push.example.org:8443"

    for endpoint <- [
          "http://push.example.org:8443/up/token",
          "https://push.example.org/up/token",
          "https://push.example.org:8443/other/path",
          "https://push.example.org:8443/up/../other",
          sub.endpoint <> "?query",
          sub.endpoint <> "%2Fextra",
          sub.endpoint <> "/extra"
        ] do
      assert is_nil(Web.unified_origin(Web.config(), endpoint))
    end

    for prefix <- [
          "http://push.test/up/",
          "https://push.test/",
          "https://a@push.test/up/",
          "https://push.test/up/?"
        ] do
      assert_raise ArgumentError, fn ->
        Web.parse!(
          Jason.encode!(%{
            key: Base.encode64(:crypto.strong_rand_bytes(32)),
            subject: "mailto:test@example.org",
            unified_push_prefixes: [prefix]
          })
        )
      end
    end
  end

  test "UnifiedPush: лимит проверок не мешает отписаться", ctx do
    http(201)
    sub = unified(ctx)
    for _ <- 1..5, do: begin_check(ctx, sub)
    assert {:error, "resource_exhausted", _, _} = set(ctx, sub)
    refute_received {:push, _, _}
    assert {:ok, _} = set(ctx, %Id.SetWebPushRequest{})
  end
end
