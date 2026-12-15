defmodule KitsulanWeb.OAuthProviderTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Identity.V1, as: I
  alias Kitsulan.{DeveloperApplications, Secret, Repo, OAuth}
  import Ecto.Query
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  @uri "https://app.example/callback"
  @verifier String.duplicate("a", 43)
  setup ctx do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    {:ok, app} = DeveloperApplications.create(ctx.owner_id, "Test")

    %{
      id: app.id,
      client: %I.OauthClient{application_id: app.id, redirect_uri: @uri},
      params: %{
        client_id: to_string(app.id),
        redirect_uri: @uri,
        response_type: "code",
        scope: "identify guilds",
        state: "a&b#c",
        code_challenge_method: "S256",
        code_challenge: Base.url_encode64(Secret.hash(@verifier), padding: false)
      }
    }
  end

  defp rpc(c, method, req, token \\ nil),
    do: call(c.conn, "kitsulan.identity.v1.IdentityService", method, req, token: token || c.user)

  defp configure(c, client),
    do: rpc(c, "ConfigureOauthClient", %I.ConfigureOauthClientRequest{client: client}, c.owner)

  defp preview(c, p),
    do: rpc(c, "PreviewOauthConsent", %I.PreviewOauthConsentRequest{query: URI.encode_query(p)})

  defp authorize(c, guilds \\ true, approve \\ true) do
    assert {:ok, info} = preview(c, c.params)

    assert {:ok, r} =
             rpc(c, "DecideOauthConsent", %I.DecideOauthConsentRequest{
               query: URI.encode_query(c.params),
               revision: info.revision,
               approve: approve,
               guilds: guilds
             })

    assert String.starts_with?(r.location, @uri <> "?")
    result = URI.decode_query(URI.parse(r.location).query)
    assert result["state"] == c.params.state
    result
  end

  defp params(c, code),
    do: %{
      grant_type: "authorization_code",
      code: code,
      redirect_uri: @uri,
      client_id: to_string(c.id),
      code_verifier: @verifier
    }

  defp post_form(p, auth \\ nil, suffix \\ "") do
    conn = build_conn() |> put_req_header("content-type", "application/x-www-form-urlencoded")

    conn =
      if auth,
        do: put_req_header(conn, "authorization", "Basic " <> Base.encode64(auth)),
        else: conn

    dispatch(conn, @endpoint, :post, "/api/v1/oauth2/token" <> suffix, URI.encode_query(p))
  end

  defp read(token, suffix \\ ""),
    do:
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> dispatch(@endpoint, :get, "/api/v10/users/@me" <> suffix, nil)

  test "guilds без профиля и истечение срока кода, доступа и согласия", c do
    c = %{c | params: %{c.params | scope: "guilds"}}
    assert {:ok, _} = configure(c, c.client)
    pending = params(c, authorize(c)["code"])
    grants = from g in "oauth_grants", where: g.application_id == ^c.id
    Repo.update_all(grants, set: [expires_at: 0])
    assert post_form(pending).status == 400
    assert OAuth.sweep() >= 1
    data = json_response(post_form(params(c, authorize(c)["code"])), 200)
    token = data["access_token"]
    assert read(token).status == 403
    assert read(token, "/guilds").status == 200
    assert :error = Kitsulan.Bots.authenticate(token)

    assert {:error, "unauthenticated", _, _} =
             rpc(c, "ListOauthApplications", %I.ListOauthApplicationsRequest{}, token)

    Repo.update_all(grants, set: [access_until: 0])
    assert read(token, "/guilds").status == 401

    p = %{
      grant_type: "refresh_token",
      client_id: to_string(c.id),
      refresh_token: data["refresh_token"]
    }

    assert post_form(Map.put(p, :scope, "identify guilds")).status == 400
    fresh = json_response(post_form(p), 200)
    assert read(fresh["access_token"], "/guilds").status == 200
    Repo.update_all(grants, set: [expires_at: 0])
    assert post_form(%{p | refresh_token: fresh["refresh_token"]}).status == 400
    assert read(fresh["access_token"], "/guilds").status == 401
  end

  test "redirect, PKCE, отказ и защита от изменения запроса", c do
    assert {:error, _, _, _} =
             rpc(c, "ConfigureOauthClient", %I.ConfigureOauthClientRequest{client: c.client})

    for uri <- [
          "http://app.example",
          "https://u@evil.com",
          "javascript:alert(1)",
          @uri <> "#fragment",
          @uri <> "?code=test"
        ] do
      assert {:error, _, _, _} = configure(c, %{c.client | redirect_uri: uri})
    end

    assert {:ok, _} = configure(c, %{c.client | redirect_uri: "http://127.0.0.1:8080/cb"})
    assert {:ok, _} = configure(c, c.client)

    for diff <- [
          %{scope: "identify email"},
          %{redirect_uri: @uri <> "/"},
          %{state: ""},
          %{code_challenge_method: "plain"},
          %{response_type: "token"}
        ] do
      assert {:error, _, _, _} = preview(c, Map.merge(c.params, diff))
    end

    assert %{"error" => "access_denied"} = authorize(c, true, false)
    {:ok, info} = preview(c, c.params)
    {:ok, _} = configure(c, c.client)

    assert {:error, _, _, _} =
             rpc(c, "DecideOauthConsent", %I.DecideOauthConsentRequest{
               query: URI.encode_query(c.params),
               revision: info.revision,
               approve: true
             })

    assert OAuth.form("scope=identify&scope=guilds") == nil
  end

  test "публичное приложение, сокращение прав, одноразовые коды, отзыв", c do
    assert {:ok, %{client_secret: ""}} = configure(c, c.client)
    p = params(c, authorize(c, false)["code"])
    assert post_form(%{p | code_verifier: String.duplicate("b", 43)}).status == 400
    assert post_form(%{p | redirect_uri: @uri <> "/"}).status == 400

    assert %{"scope" => "identify", "access_token" => token, "expires_in" => 3600} =
             json_response(post_form(p), 200)

    assert %{"username" => _} = profile = json_response(read(token), 200)
    refute Map.has_key?(profile, "email")
    assert read(token, "/guilds").status == 403
    assert read(c.user).status == 401
    assert post_form(p).status == 400
    assert read(token).status == 401
    token = json_response(post_form(params(c, authorize(c)["code"])), 200)["access_token"]

    assert Enum.any?(
             json_response(read(token, "/guilds"), 200),
             &(&1["id"] == to_string(c.guild_id))
           )

    assert {:ok, %{grants: [_], clients: []}} =
             rpc(c, "ListOauthApplications", %I.ListOauthApplicationsRequest{})

    assert {:ok, _} = rpc(c, "RevokeOauthGrant", %I.RevokeOauthGrantRequest{application_id: c.id})
    assert read(token).status == 401
  end

  test "секрет, ротация refresh, повторное использование, срок и отзыв", c do
    client = %{c.client | confidential: true}
    assert {:ok, %{client_secret: secret}} = configure(c, client)
    p = params(c, authorize(c)["code"])
    assert post_form(p).status == 401
    auth = "#{c.id}:#{secret}"
    data = json_response(post_form(Map.delete(p, :client_id), auth), 200)
    refresh = %{grant_type: "refresh_token", refresh_token: data["refresh_token"]}

    Repo.update_all(from(g in "oauth_grants", where: g.application_id == ^c.id),
      set: [expires_at: System.system_time(:second) + 100]
    )

    next = json_response(post_form(refresh, auth), 200)
    assert next["expires_in"] in 1..100
    assert next["refresh_token"] != data["refresh_token"]
    assert read(data["access_token"]).status == 401
    assert read(next["access_token"]).status == 200
    assert post_form(refresh, auth).status == 400
    assert read(next["access_token"]).status == 401
    token = json_response(post_form(params(c, authorize(c)["code"]), auth), 200)["access_token"]
    assert post_form(%{token: token}, auth, "/revoke").status == 200
    assert read(token).status == 401
    token = json_response(post_form(params(c, authorize(c)["code"]), auth), 200)["access_token"]
    assert {:ok, _} = configure(c, client)
    assert read(token).status == 401
    assert post_form(p, auth).status == 401
  end
end
