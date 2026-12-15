defmodule Kitsulan.Identity.OAuth do
  @moduledoc "Р400. Подтверждение профиля через OAuth 2.0 или OIDC. Токены провайдера не сохраняются."
  alias Kitsulan.Identity.Connections
  alias KitsulanWeb.Endpoint
  alias Phoenix.Token

  def providers do
    case Application.get_env(:kitsulan, :connection_providers, "") do
      "" -> []
      json -> parse!(json)
    end
  end

  def parse!(json) do
    %{"origin" => origin, "providers" => list} = Jason.decode!(json)
    true = URI.parse(https!(origin)).path in [nil, ""]
    result = Enum.map(list, &provider!(&1, origin))
    true = length(Enum.uniq_by(result, & &1.id)) == length(result)
    result
  rescue
    _ -> raise ArgumentError, "Проверьте KITSULAN_CONNECTION_PROVIDERS"
  end

  defp https!(url) do
    {:ok, %URI{scheme: "https", host: host, userinfo: nil, query: nil, fragment: nil, port: port}} =
      URI.new(url)

    true = host not in [nil, ""] and port in 1..65535 and not String.contains?(url, "\\")
    url
  end

  defp provider!(p, origin) do
    id = p["id"]
    true = id not in ["domain", "bluesky"] and Regex.match?(~r/\A[a-z][a-z0-9_-]{0,47}\z/, id)
    true = Enum.all?(~w(name client_id client_secret), &(is_binary(p[&1]) and p[&1] != ""))
    oidc = p["issuer"] != nil
    login = Map.get(p, "login", false)
    true = is_boolean(login) and (not login or oidc)
    scope = Map.get(p, "scope", if(oidc, do: "openid profile", else: ""))
    true = "openid" in String.split(scope) == oidc
    profile = if p["profile"], do: String.trim_trailing(https!(p["profile"]), "/") <> "/"
    auth = Map.get(p, "auth", "post")
    true = auth in ["basic", "post"]

    %{
      id: id,
      login: login,
      name: p["name"],
      origin: origin,
      client: p["client_id"],
      secret: p["client_secret"],
      authorize: https!(p["authorize"]),
      token: https!(p["token"]),
      scope: scope,
      auth: auth,
      userinfo: https!(p["userinfo"]),
      profile: profile,
      issuer: oidc && https!(p["issuer"]),
      jwks: oidc && https!(p["jwks"]),
      subject: if(oidc, do: "sub", else: Map.get(p, "subject", "id")),
      username: Map.get(p, "username", if(oidc, do: "preferred_username", else: "login"))
    }
  end

  def find(id), do: Enum.find(providers(), &(&1.id == id))

  # Вход привязан к этой конфигурации, даже если администратор повторно использовал id.
  def provider_key(p) do
    Kitsulan.Secret.hash(
      :erlang.term_to_binary(
        {p.id, p.issuer, p.client, p.authorize, p.token, p.userinfo, p.jwks, p.subject}
      )
    )
  end

  defp random, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  defp redirect(p), do: p.origin <> "/connections/oauth/callback/" <> p.id

  def start(uid, id) do
    with p when not is_nil(p) <- find(id),
         {:ok, key} <- Connections.begin_oauth(uid) do
      ticket = Token.encrypt(Endpoint, "oauth-start", {:link, uid, key, id, provider_key(p)})
      {:ok, p.origin <> "/connections/oauth/start?ticket=" <> ticket}
    else
      nil -> {:error, Kitsulan.Error.invalid("provider_id", "провайдер недоступен")}
      error -> error
    end
  end

  def authorize(ticket) do
    with {:ok, intent} <- Token.decrypt(Endpoint, "oauth-start", ticket, max_age: 600),
         {:ok, p, context} <- resolve(intent) do
      flow =
        Map.merge(context, %{
          id: p.id,
          intent: intent,
          verifier: random(),
          state: random(),
          nonce: random()
        })

      challenge = Base.url_encode64(:crypto.hash(:sha256, flow.verifier), padding: false)

      query = %{
        response_type: "code",
        client_id: p.client,
        redirect_uri: redirect(p),
        state: flow.state,
        code_challenge_method: "S256",
        code_challenge: challenge
      }

      query = if p.scope == "", do: query, else: Map.put(query, :scope, p.scope)
      query = if p.issuer, do: Map.put(query, :nonce, flow.nonce), else: query
      {:ok, p.authorize <> "?" <> URI.encode_query(query), flow}
    end
  end

  defp resolve({:link, uid, key, id, stamp}) do
    with p when not is_nil(p) <- find(id),
         true <- provider_key(p) == stamp and Connections.oauth_active?(uid, key) do
      {:ok, p, %{uid: uid, key: key}}
    end
  end

  defp resolve({:login, id, stamp, hash, expires}) do
    with %{login: true} = p <- find(id),
         true <- provider_key(p) == stamp and expires > System.system_time(:second) do
      {:ok, p, %{login: true, hash: hash, expires: expires}}
    end
  end

  defp resolve(_), do: :error

  def login_ticket(p, hash) do
    intent = {:login, p.id, provider_key(p), hash, System.system_time(:second) + 300}

    p.origin <>
      "/connections/oauth/start?ticket=" <> Token.encrypt(Endpoint, "oauth-start", intent)
  end

  def exchange(
        %{id: id, state: state, intent: intent} = flow,
        id,
        %{"state" => state, "code" => code} = params
      )
      when is_binary(code) and byte_size(code) in 1..4096 do
    with {:ok, p, _} <- resolve(intent),
         true <-
           not Map.has_key?(params, "error") and Map.get(params, "iss", p.issuer) == p.issuer,
         {:ok, %{"access_token" => access} = tokens} when is_binary(access) and access != "" <-
           token(p, flow, code),
         {:ok, subject} <- identity(p, flow, tokens),
         {:ok, user} <- request(p.userinfo, auth: {:bearer, access}),
         true <- subject == nil or user["sub"] == subject,
         sub when is_integer(sub) or is_binary(sub) <- user[p.subject],
         true <- valid?(to_string(sub)),
         name when is_binary(name) <- user[p.username],
         true <- valid?(name) do
      url =
        if p.profile && Regex.match?(~r/\A[\p{L}\p{N}_@-][\p{L}\p{N}_.@-]*\z/u, name),
          do: p.profile <> URI.encode(name, &URI.char_unreserved?/1),
          else: ""

      {:ok,
       %{
         provider: id,
         subject: to_string(sub),
         name: name,
         url: url,
         provider_key: provider_key(p)
       }}
    else
      _ -> :error
    end
  end

  def exchange(_, _, _), do: :error

  defp valid?(s),
    do:
      byte_size(s) in 1..255 and String.trim(s) != "" and not Regex.match?(~r/[\p{Cc}\p{Cf}]/u, s)

  defp token(p, flow, code) do
    form = [
      grant_type: "authorization_code",
      code: code,
      redirect_uri: redirect(p),
      code_verifier: flow.verifier
    ]

    if p.auth == "basic" do
      request(p.token,
        method: :post,
        form: form,
        auth: {:basic, URI.encode_www_form(p.client) <> ":" <> URI.encode_www_form(p.secret)}
      )
    else
      request(p.token,
        method: :post,
        form: form ++ [client_id: p.client, client_secret: p.secret]
      )
    end
  end

  defp identity(%{issuer: false}, _, _), do: {:ok, nil}

  defp identity(p, flow, %{"id_token" => jwt}) when is_binary(jwt) do
    now = System.system_time(:second)

    with {:ok, %{"keys" => keys}} <- request(p.jwks, []),
         %{"kid" => kid} when is_binary(kid) <- JOSE.JWT.peek_protected(jwt).fields,
         %{"kty" => "RSA"} = key <- Enum.find(keys, &(&1["kid"] == kid)),
         true <- key["use"] in [nil, "sig"] and key["alg"] in [nil, "RS256"],
         {true, %{fields: claims}, _} <-
           JOSE.JWT.verify_strict(JOSE.JWK.from_map(key), ["RS256"], jwt),
         %{"sub" => sub, "exp" => exp, "iat" => iat, "aud" => aud} when is_binary(sub) <- claims,
         true <- claims["iss"] == p.issuer and claims["nonce"] == flow.nonce,
         true <- List.wrap(aud) == [p.client] and Map.get(claims, "azp", p.client) == p.client,
         true <-
           is_integer(exp) and exp > now and is_integer(iat) and iat <= now + 60 and
             Map.get(claims, "nbf", 0) <= now do
      {:ok, sub}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp identity(_, _, _), do: :error

  defp request(url, opts) do
    defaults = [
      url: url,
      headers: [{"accept", "application/json"}],
      redirect: false,
      retry: false,
      receive_timeout: 5000
    ]

    case Req.request(defaults ++ opts ++ Application.get_env(:kitsulan, :oauth_http_options, [])) do
      {:ok, %{status: 200, body: body}} when is_map(body) -> {:ok, body}
      _ -> :error
    end
  rescue
    _ -> :error
  end
end
