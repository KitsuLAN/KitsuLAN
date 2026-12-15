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
          subject: "mailto:test@example.org"
        })
      )

    :persistent_term.put(Web, config)
    Application.put_env(:kitsulan, :web_push_http_options, plug: {Req.Test, __MODULE__})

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

  defp http(status) do
    pid = self()

    Req.Test.stub(__MODULE__, fn req ->
      {:ok, body, req} = Plug.Conn.read_body(req)
      send(pid, {:push, Plug.Conn.get_req_header(req, "authorization"), body})
      Plug.Conn.send_resp(req, status, "")
    end)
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

  test "подписка устройства, закрытое хранение и отзыв", ctx do
    refute status(ctx).subscribed

    for url <- [
          "http://fcm.googleapis.com/fcm/send/x",
          "https://127.0.0.1/fcm/send/secret",
          "https://fcm.googleapis.com@local.test/send",
          "https://fcm.googleapis.com:444/send",
          "https://fcm.googleapis.com.evil.test/send"
        ] do
      assert {:error, _, _, _} = set(ctx, %{ctx.sub | endpoint: url})
    end

    assert {:error, _, _, _} = set(ctx, %{ctx.sub | p256dh: <<4, 0::512>>})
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
end
