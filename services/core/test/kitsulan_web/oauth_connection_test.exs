defmodule KitsulanWeb.OAuthConnectionTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Identity.{Connections, OAuth}
  alias Kitsulan.Identity.V1, as: Id

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  @provider %{
    "id" => "git",
    "name" => "Git",
    "client_id" => "client",
    "client_secret" => "secret",
    "authorize" => "https://git.test/login",
    "token" => "https://git.test/token",
    "userinfo" => "https://git.test/user",
    "profile" => "https://git.test/"
  }
  defp config(p), do: Jason.encode!(%{origin: "https://chat.test", providers: [p]})

  setup do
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

    :ok
  end

  test "публичный список и замена незавершённой попытки", ctx do
    {:ok, info} =
      call(
        ctx.conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Kitsulan.Instance.V1.GetInstanceInfoRequest{}
      )

    assert [%{id: "git", name: "Git"}] = info.connection_providers
    {:ok, first} = OAuth.start(ctx.user_id, "git")
    {:ok, _} = OAuth.start(ctx.user_id, "git")
    assert response(get(build_conn(), "/connections/oauth/start?" <> URI.parse(first).query), 400)
    assert {:error, _} = OAuth.start(ctx.user_id, "unknown")
  end

  defp begin_flow(ctx) do
    {:ok, res} =
      call(
        ctx.conn,
        "kitsulan.identity.v1.IdentityService",
        "BeginOAuthConnection",
        %Id.BeginOAuthConnectionRequest{provider_id: "git"},
        token: ctx.user
      )

    conn =
      get(
        build_conn(),
        URI.parse(res.authorize_url)
        |> Map.fetch!(:query)
        |> then(&("/connections/oauth/start?" <> &1))
      )

    query = redirected_to(conn) |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert query["redirect_uri"] == "https://chat.test/connections/oauth/callback/git"
    assert query["code_challenge_method"] == "S256"
    {conn, query}
  end

  test "привязка только в исходном браузере с явным подтверждением, без повторного использования",
       ctx do
    {conn, query} = begin_flow(ctx)

    Req.Test.stub(__MODULE__, fn req ->
      case req.request_path do
        "/token" ->
          {:ok, body, req} = Plug.Conn.read_body(req)
          fields = URI.decode_query(body)
          assert fields["client_secret"] == "secret"

          assert Base.url_encode64(:crypto.hash(:sha256, fields["code_verifier"]), padding: false) ==
                   query["code_challenge"]

          Req.Test.json(req, %{access_token: "access"})

        "/user" ->
          assert get_req_header(req, "authorization") == ["Bearer access"]
          Req.Test.json(req, %{id: 42, login: "otter", html_url: "https://other.test"})
      end
    end)

    cb = "/connections/oauth/callback/git?code=test&state=" <> query["state"]
    assert html_response(get(build_conn(), cb), 400) =~ ~s(href="/passkey/page.css")
    assert response(get(recycle(conn), cb <> "x"), 400)
    page = get(recycle(conn), cb)
    body = html_response(page, 200)
    assert body =~ "otter"
    assert body =~ ~s(href="/passkey/page.css")
    assert [policy] = get_resp_header(page, "content-security-policy")
    assert policy =~ "style-src 'self'"
    assert policy =~ "default-src 'none'"
    assert policy =~ "form-action 'self'"
    assert policy =~ "frame-ancestors 'none'"
    [_, csrf] = Regex.run(~r/name="csrf" value="([^"]+)"/, body)
    path = "/connections/oauth/confirm"
    assert response(post(recycle(page), path, %{"csrf" => "bad"}), 400)
    assert Connections.list(ctx.user_id, ctx.user_id) == []
    assert response(post(recycle(page), path, %{"csrf" => csrf}), 200)

    assert [%{id: id, provider: "git", url: "https://git.test/otter", visibility_flags: 0}] =
             Connections.list(ctx.user_id, ctx.user_id)

    assert [] == Connections.list(ctx.user_id, ctx.owner_id)
    assert {:ok, :ok} = Connections.update(ctx.user_id, id, 1)
    assert [%{id: ^id}] = Connections.list(ctx.user_id, ctx.owner_id)
    Application.put_env(:kitsulan, :connection_providers, "")
    assert [] == Connections.list(ctx.user_id, ctx.owner_id)
    Application.put_env(:kitsulan, :connection_providers, config(@provider))
    assert {:ok, []} = Connections.remove(ctx.user_id, id)
    assert response(post(recycle(page), path, %{"csrf" => csrf}), 400)
  end

  test "OIDC сверяет подпись, nonce и sub из UserInfo", ctx do
    p = Map.merge(@provider, %{"issuer" => "https://git.test", "jwks" => "https://git.test/keys"})
    Application.put_env(:kitsulan, :connection_providers, config(p))
    {conn, query} = begin_flow(ctx)
    key = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public} = JOSE.JWK.to_public_map(key)
    now = System.system_time(:second)

    claims = %{
      "iss" => p["issuer"],
      "aud" => "client",
      "iat" => now,
      "exp" => now + 120,
      "sub" => "abc",
      "nonce" => query["nonce"]
    }

    cb = "/connections/oauth/callback/git?code=test&state=" <> query["state"]

    for {overrides, sub, signing, expected} <- [
          {%{}, "xyz", key, 400},
          {%{"nonce" => "wrong"}, "abc", key, 400},
          {%{}, "abc", JOSE.JWK.generate_key({:rsa, 2048}), 400},
          {%{}, "abc", key, 200}
        ] do
      {_, token} =
        JOSE.JWT.sign(signing, %{"alg" => "RS256", "kid" => "test"}, Map.merge(claims, overrides))
        |> JOSE.JWS.compact()

      Req.Test.stub(__MODULE__, fn req ->
        case req.request_path do
          "/token" -> Req.Test.json(req, %{access_token: "access", id_token: token})
          "/keys" -> Req.Test.json(req, %{keys: [Map.put(public, "kid", "test")]})
          "/user" -> Req.Test.json(req, %{sub: sub, preferred_username: "alice"})
        end
      end)

      assert response(get(recycle(conn), cb), expected)
    end
  end

  test "не допускает подмену доменов, HTTP и повторяющиеся id" do
    for p <- [%{"id" => "domain"}, %{"token" => "http://git.test/token"}] do
      assert_raise ArgumentError, fn -> OAuth.parse!(config(Map.merge(@provider, p))) end
    end

    assert_raise ArgumentError, fn ->
      OAuth.parse!(
        Jason.encode!(%{origin: "https://chat.test", providers: [@provider, @provider]})
      )
    end
  end
end
