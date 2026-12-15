defmodule KitsulanWeb.SsoLoginTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Identity.{Connections, OAuth, Mailer, Totp}
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Repo
  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  @provider %{
    "id" => "club",
    "name" => "Club",
    "client_id" => "client",
    "client_secret" => "private",
    "authorize" => "https://id.test/authorize",
    "token" => "https://id.test/token",
    "userinfo" => "https://id.test/user",
    "issuer" => "https://id.test",
    "jwks" => "https://id.test/keys",
    "login" => true
  }
  defp config(p), do: Jason.encode!(%{origin: "https://chat.test", providers: [p]})
  defp configure(p), do: Application.put_env(:kitsulan, :connection_providers, config(p))
  @password "пароль-лисы"
  setup do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    on_exit(fn -> :ets.delete_all_objects(Kitsulan.RateLimit) end)

    for {key, value} <- [
          connection_providers: config(@provider),
          oauth_http_options: [plug: {Req.Test, __MODULE__}]
        ] do
      old = Application.fetch_env(:kitsulan, key)
      Application.put_env(:kitsulan, key, value)

      on_exit(fn ->
        case old do
          {:ok, v} -> Application.put_env(:kitsulan, key, v)
          :error -> Application.delete_env(:kitsulan, key)
        end
      end)
    end

    %{key: JOSE.JWK.generate_key({:rsa, 2048})}
  end

  defp rpc(ctx, method, r, auth \\ true),
    do:
      call(
        ctx.conn,
        "kitsulan.identity.v1.IdentityService",
        method,
        r,
        if(auth, do: [token: ctx.user], else: [])
      )

  defp browser(ctx, url, sub \\ "external-1") do
    conn = get(build_conn(), "/connections/oauth/start?" <> URI.parse(url).query)
    params = redirected_to(conn) |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    now = System.system_time(:second)
    {_, public} = JOSE.JWK.to_public_map(ctx.key)

    {_, jwt} =
      JOSE.JWT.sign(ctx.key, %{"alg" => "RS256", "kid" => "test"}, %{
        "iss" => @provider["issuer"],
        "aud" => "client",
        "iat" => now,
        "exp" => now + 120,
        "nonce" => params["nonce"],
        "sub" => sub
      })
      |> JOSE.JWS.compact()

    Req.Test.stub(__MODULE__, fn req ->
      case req.request_path do
        "/token" -> Req.Test.json(req, %{access_token: "access", id_token: jwt})
        "/keys" -> Req.Test.json(req, %{keys: [Map.put(public, "kid", "test")]})
        "/user" -> Req.Test.json(req, %{sub: sub, preferred_username: "alice"})
      end
    end)

    get(recycle(conn), "/connections/oauth/callback/club?code=ok&state=" <> params["state"])
  end

  defp link(ctx) do
    {:ok, resp} =
      rpc(ctx, "BeginOAuthConnection", %Id.BeginOAuthConnectionRequest{provider_id: "club"})

    page = browser(ctx, resp.authorize_url)
    [_, csrf] = Regex.run(~r/name="csrf" value="([^"]+)"/, html_response(page, 200))
    assert response(post(recycle(page), "/connections/oauth/confirm", %{"csrf" => csrf}), 200)

    {:ok, %{connections: [%{enabled: false, available: true, id: id}]}} =
      rpc(ctx, "ListSsoConnections", %Id.ListSsoConnectionsRequest{})

    id
  end

  defp set(ctx, id, enabled),
    do:
      rpc(ctx, "SetSsoLogin", %Id.SetSsoLoginRequest{
        id: id,
        enabled: enabled,
        password: @password
      })

  defp start(ctx),
    do: rpc(ctx, "BeginSsoLogin", %Id.BeginSsoLoginRequest{provider_id: "club"}, false)

  defp ready(ctx) do
    {:ok, r} = start(ctx)
    refute String.contains?(r.authorize_url, r.secret)
    body = html_response(browser(ctx, r.authorize_url), 200)
    refute body =~ "kls_"
    [_, code] = Regex.run(~r/<code>([^<]+)<\/code>/, body)
    %Id.FinishSsoLoginRequest{secret: r.secret, code: code}
  end

  defp finish(ctx, r), do: rpc(ctx, "FinishSsoLogin", r, false)

  test "вход только по привязке владельца с двумя разрешениями и разовым кодом", ctx do
    {:ok, info} =
      call(
        ctx.conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Kitsulan.Instance.V1.GetInstanceInfoRequest{}
      )

    assert [%{login_enabled: true}] = info.connection_providers
    assert [:LINKED_PROVIDER_OIDC] = info.login_providers
    {:ok, r} = start(ctx)
    assert response(browser(ctx, r.authorize_url), 400)
    id = link(ctx)
    assert response(browser(ctx, r.authorize_url), 400)

    assert {:error, _, _, _} =
             rpc(ctx, "SetSsoLogin", %Id.SetSsoLoginRequest{
               id: id,
               enabled: true,
               password: "wrong"
             })

    assert {:ok, _} = set(ctx, id, true)
    assert [] == Connections.list(ctx.user_id, ctx.owner_id)
    assert response(browser(ctx, r.authorize_url, "another-sub"), 400)
    code = ready(ctx)
    assert {:error, _, _, _} = finish(ctx, %{code | secret: r.secret})
    assert {:error, _, _, _} = finish(ctx, %{code | code: "00000-00000"})
    assert {:ok, %{user: %{user_id: uid}, session: %{token: "kls_" <> _}}} = finish(ctx, code)
    assert uid == ctx.user_id
    assert {:error, _, _, _} = finish(ctx, code)
  end

  test "нельзя включить чужую или старую привязку без отпечатка провайдера", ctx do
    id = link(ctx)
    assert {:error, _, _, _} = set(%{ctx | user: ctx.owner}, id, true)
    Repo.query!("UPDATE profile_connections SET provider_key=NULL WHERE id=$1", [id])

    assert {:ok, %{connections: [%{enabled: false, available: false}]}} =
             rpc(ctx, "ListSsoConnections", %Id.ListSsoConnectionsRequest{})

    assert {:error, _, _, _} = set(ctx, id, true)
  end

  test "отзыв, смена issuer, истечение, отвязка и блокировка", ctx do
    id = link(ctx)
    {:ok, _} = set(ctx, id, true)
    code = ready(ctx)
    {:ok, _} = set(ctx, id, false)
    {:ok, _} = set(ctx, id, true)
    assert {:error, _, _, _} = finish(ctx, code)
    code = ready(ctx)
    configure(%{@provider | "issuer" => "https://other.test"})
    assert {:error, _, _, _} = finish(ctx, code)
    configure(%{@provider | "login" => false})
    assert {:error, _, _, _} = start(ctx)
    assert {:error, _, _, _} = finish(ctx, code)
    configure(@provider)
    Repo.query!("UPDATE sso_logins SET expires_at=now()")
    assert {:error, _, _, _} = finish(ctx, code)
    assert Kitsulan.Identity.Sso.sweep() > 0
    code = ready(ctx)
    Repo.query!("UPDATE users SET deactivated_at=now() WHERE id=$1", [ctx.user_id])
    assert {:error, _, _, _} = finish(ctx, code)
    Repo.query!("UPDATE users SET deactivated_at=NULL WHERE id=$1", [ctx.user_id])
    assert {:ok, _} = Connections.remove(ctx.user_id, id)
    assert {:error, _, _, _} = finish(ctx, code)
  end

  test "проверка IP и второй фактор обязательны также для OIDC", ctx do
    old = Mailer.config()
    :persistent_term.put(Mailer, %{key: :crypto.strong_rand_bytes(32), test: self()})
    on_exit(fn -> :persistent_term.put(Mailer, old) end)
    id = link(ctx)
    {:ok, _} = set(ctx, id, true)
    addr = "test@example.org"

    {:ok, _} =
      rpc(ctx, "BeginEmailChange", %Id.BeginEmailChangeRequest{address: addr, password: @password})

    assert_receive {:email, ^addr, "link", mail}, 2000

    {:ok, _} =
      rpc(ctx, "UpdateEmail", %Id.UpdateEmailRequest{
        address: addr,
        password: @password,
        check_ip: true,
        code: mail
      })

    key = :crypto.strong_rand_bytes(20)
    step = Totp.step(System.os_time(:second))

    {:ok, _} =
      rpc(ctx, "EnableTotp", %Id.EnableTotpRequest{
        secret: Totp.encode_secret(key),
        code: Totp.code(key, step),
        confirmation: {:password, @password}
      })

    assert {:error, _, _, _} = set(ctx, id, false)
    r = ready(ctx)
    assert {:ok, %{email_code_required: true, session: nil}} = finish(ctx, r)
    assert_receive {:email, ^addr, "ip", ip}, 2000
    assert {:error, _, _, _} = finish(ctx, %{r | email_code: "bad"})
    assert {:ok, %{totp_required: true, session: nil}} = finish(ctx, %{r | email_code: ip})
    assert {:error, _, _, _} = finish(ctx, %{r | totp: "bad"})
    assert {:ok, %{session: %{}}} = finish(ctx, %{r | totp: Totp.code(key, step + 1)})
  end

  test "OAuth без OIDC не подходит для входа" do
    assert_raise ArgumentError, fn ->
      OAuth.parse!(config(Map.drop(@provider, ["issuer", "jwks"])))
    end
  end

  test "SSO: второй шаг ключом или резервным кодом", ctx do
    id = link(ctx)
    {:ok, _} = set(ctx, id, true)

    {:ok, opts} =
      rpc(ctx, "GetPasskeyRegistrationOptions", %Id.GetPasskeyRegistrationOptionsRequest{})

    key = KitsulanWeb.SoftPasskey.new(opts.user_handle)
    {client, attestation} = KitsulanWeb.SoftPasskey.attest(key, opts.challenge)

    {:ok, _} =
      rpc(ctx, "RegisterPasskey", %Id.RegisterPasskeyRequest{
        challenge: opts.challenge,
        client_data_json: client,
        attestation_object: attestation,
        label: "Телефон",
        confirmation: {:password, @password}
      })

    {:ok, %{backup_codes: [backup | _]}} =
      rpc(ctx, "SetPasskeySecondFactor", %Id.SetPasskeySecondFactorRequest{
        enabled: true,
        confirmation: {:password, @password}
      })

    r = ready(ctx)

    {:ok, %{session: nil, passkey_options: options, backup_allowed: true, totp_required: false}} =
      finish(ctx, r)

    signed =
      struct!(
        Id.PasskeyAssertion,
        KitsulanWeb.SoftPasskey.assert(key, options.challenge, count: 1)
      )

    assert {:ok, %{session: %{}}} = finish(ctx, %{r | passkey: signed})
    assert {:error, _, _, _} = finish(ctx, %{r | passkey: signed})
    assert {:ok, %{session: %{}}} = finish(ctx, %{ready(ctx) | totp: backup})
  end
end
