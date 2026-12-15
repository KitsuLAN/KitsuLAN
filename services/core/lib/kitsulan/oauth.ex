defmodule Kitsulan.OAuth do
  @moduledoc "Пользовательские разрешения Р416. Сессии и токены ботов здесь не выдаются."
  import Ecto.Query
  alias Kitsulan.{Error, Repo, Secret, Snowflake}
  alias Kitsulan.Identity.User
  alias Kitsulan.Guilds.{Guild, Member}

  defp now, do: System.system_time(:second)

  defp random(prefix),
    do: prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  defp invalid, do: Error.invalid("oauth", "Проверьте параметры OAuth2 и повторите запрос")

  def clients(uid) do
    Repo.all(
      from c in "oauth_clients",
        join: a in "developer_applications",
        on: a.id == c.application_id,
        where: a.user_id == ^uid,
        select: %{
          application_id: a.id,
          redirect_uri: c.redirect_uri,
          confidential: not is_nil(c.secret_hash)
        }
    )
  end

  def grants(uid) do
    Repo.all(
      from g in "oauth_grants",
        join: a in "developer_applications",
        on: a.id == g.application_id,
        where: g.user_id == ^uid and g.expires_at > ^now() and not is_nil(g.access_hash),
        group_by: [a.id, a.name, g.scope],
        order_by: a.id,
        select: %{
          application_id: a.id,
          name: a.name,
          scope: g.scope,
          expires_at: max(g.expires_at)
        }
    )
  end

  def configure(uid, %{client: %{application_id: id} = c, disable: disable})
      when id in 1..9_223_372_036_854_775_807 do
    Repo.transaction(fn ->
      unless disable or callback?(c.redirect_uri), do: Repo.rollback(invalid())

      unless Repo.one(
               from a in "developer_applications",
                 where: a.id == ^id and a.user_id == ^uid,
                 select: a.id,
                 lock: "FOR UPDATE"
             ),
             do: Repo.rollback(invalid())

      Repo.delete_all(from x in "oauth_clients", where: x.application_id == ^id)

      if disable do
        ""
      else
        secret = if c.confidential, do: random("klos_")

        Repo.insert_all("oauth_clients", [
          %{
            application_id: id,
            version: Snowflake.next_id(),
            redirect_uri: c.redirect_uri,
            secret_hash: secret && Secret.hash(secret)
          }
        ])

        secret || ""
      end
    end)
  end

  def configure(_, _), do: {:error, invalid()}

  # Один буквальный адрес. Не принимаем неоднозначные authority и параметры ответа.
  defp callback?(uri) do
    with true <- byte_size(uri) <= 2048,
         true <-
           Regex.match?(
             ~r/\Ahttps?:\/\/(?:[a-zA-Z0-9.-]+|\[::1\])(?::[0-9]+)?(?:\/[a-zA-Z0-9._~\/-]*)?\z/,
             uri
           ),
         {:ok, %URI{scheme: scheme, host: host, port: port}} <- URI.new(uri) do
      port in 1..65535 and (scheme == "https" or host in ["localhost", "127.0.0.1", "::1"])
    else
      _ -> false
    end
  end

  def revoke(uid, id) when id in 1..9_223_372_036_854_775_807 do
    Repo.delete_all(
      from g in "oauth_grants", where: g.user_id == ^uid and g.application_id == ^id
    )

    :ok
  end

  def revoke(_, _), do: {:error, invalid()}

  def sweep do
    {count, _} = Repo.delete_all(from g in "oauth_grants", where: g.expires_at <= ^now())
    count
  end

  def form(body) when byte_size(body) <= 8192 do
    Enum.reduce_while(URI.query_decoder(body), %{}, fn {k, v}, acc ->
      if Map.has_key?(acc, k) or !String.valid?(k) or !String.valid?(v),
        do: {:halt, nil},
        else: {:cont, Map.put(acc, k, v)}
    end)
  rescue
    ArgumentError -> nil
  end

  def form(_), do: nil

  defp active do
    from u in User,
      where:
        is_nil(u.deleted_at) and is_nil(u.deletion_at) and is_nil(u.deactivated_at) and
          is_nil(u.self_disabled_at)
  end

  defp client(id) when is_binary(id) and byte_size(id) <= 19 do
    with {n, ""} when n in 1..9_223_372_036_854_775_807 <- Integer.parse(id),
         true <- to_string(n) == id do
      Repo.one(
        from c in "oauth_clients",
          join: a in "developer_applications",
          on: a.id == c.application_id,
          join: owner in ^active(),
          on: owner.id == a.user_id,
          where: a.id == ^n,
          select: %{
            id: a.id,
            name: a.name,
            uri: c.redirect_uri,
            secret: c.secret_hash,
            version: c.version
          },
          lock: "FOR SHARE"
      )
    else
      _ -> nil
    end
  end

  defp client(_), do: nil

  def consent(user, req) do
    Repo.transaction(fn ->
      with %{
             "response_type" => "code",
             "code_challenge_method" => "S256",
             "code_challenge" => challenge,
             "state" => state,
             "redirect_uri" => uri,
             "scope" => scope,
             "client_id" => id
           } <- form(req.query),
           true <- byte_size(state) in 1..512 and not String.contains?(state, ["\r", "\n", <<0>>]),
           {:ok, <<_::256>>} <- Base.url_decode64(challenge, padding: false),
           true <- byte_size(challenge) == 43,
           scopes when scopes in [["identify"], ["guilds"], ["guilds", "identify"]] <-
             Enum.sort(String.split(scope, " ")),
           %{uri: ^uri} = c <- client(id) do
        rev =
          Secret.hash(:erlang.term_to_binary({c.version, c.name, user.id, req.query}))
          |> Base.url_encode64(padding: false)

        case req do
          %{revision: ^rev, approve: approve, guilds: guilds} ->
            result =
              if approve do
                allowed = if guilds, do: scopes, else: List.delete(scopes, "guilds")

                if allowed == [] or (guilds and "guilds" not in scopes),
                  do: Repo.rollback(invalid())

                code = random("kloc_")

                Repo.insert_all("oauth_grants", [
                  %{
                    id: Snowflake.next_id(),
                    application_id: c.id,
                    user_id: user.id,
                    code_hash: Secret.hash(code),
                    challenge: challenge,
                    scope: Enum.join(allowed, " "),
                    expires_at: now() + 120
                  }
                ])

                %{code: code}
              else
                %{error: "access_denied"}
              end

            %{location: uri <> "?" <> URI.encode_query(Map.put(result, :state, state))}

          %{revision: _} ->
            Repo.rollback(invalid())

          _ ->
            %{
              name: c.name,
              application_id: c.id,
              username: user.username,
              redirect_uri: uri,
              scope: scope,
              revision: rev
            }
        end
      else
        _ -> Repo.rollback(invalid())
      end
    end)
  end

  def exchange(params, revoke?) do
    case Repo.transaction(fn ->
           c = client(params["client_id"])

           unless c && authentic?(c.secret, params["client_secret"]),
             do: Repo.rollback(:invalid_client)

           cond do
             revoke? ->
               digest = Secret.hash(params["token"] || "")

               Repo.delete_all(
                 from g in "oauth_grants",
                   where:
                     g.application_id == ^c.id and
                       (g.access_hash == ^digest or g.refresh_hash == ^digest)
               )

               :ok

             params["grant_type"] == "authorization_code" ->
               code(c, params)

             params["grant_type"] == "refresh_token" ->
               refresh(c, params)

             true ->
               Repo.rollback(:unsupported_grant_type)
           end
         end) do
      {:ok, :replayed} -> {:error, :invalid_grant}
      result -> result
    end
  end

  defp authentic?(nil, nil), do: true

  defp authentic?(hash, value) when is_binary(hash) and is_binary(value),
    do: Plug.Crypto.secure_compare(hash, Secret.hash(value))

  defp authentic?(_, _), do: false

  defp lookup(client_id, field, digest) do
    Repo.one(
      from g in "oauth_grants",
        where:
          g.application_id == ^client_id and field(g, ^field) == ^digest and g.expires_at > ^now(),
        select: %{
          id: g.id,
          user_id: g.user_id,
          scope: g.scope,
          challenge: g.challenge,
          expires_at: g.expires_at,
          used: not is_nil(g.access_hash)
        },
        lock: "FOR UPDATE"
    )
  end

  defp code(c, p) do
    verifier = p["code_verifier"] || ""

    unless p["redirect_uri"] == c.uri and Regex.match?(~r/\A[A-Za-z0-9._~-]{43,128}\z/, verifier),
      do: Repo.rollback(:invalid_grant)

    g = lookup(c.id, :code_hash, Secret.hash(p["code"] || ""))

    unless g &&
             Plug.Crypto.secure_compare(
               g.challenge,
               Base.url_encode64(Secret.hash(verifier), padding: false)
             ),
           do: Repo.rollback(:invalid_grant)

    if g.used, do: replay(g.id), else: issue(g, now() + 30 * 86400)
  end

  defp refresh(c, p) do
    digest = Secret.hash(p["refresh_token"] || "")

    case lookup(c.id, :refresh_hash, digest) do
      nil ->
        # Отзыв должен зафиксироваться даже при ответе invalid_grant.
        id =
          Repo.one(
            from h in "oauth_used_refresh",
              join: g in "oauth_grants",
              on: g.id == h.grant_id,
              where: h.digest == ^digest and g.application_id == ^c.id,
              select: g.id
          )

        if id, do: replay(id), else: Repo.rollback(:invalid_grant)

      g ->
        if p["scope"] && Enum.sort(String.split(p["scope"], " ")) != String.split(g.scope, " "),
          do: Repo.rollback(:invalid_scope)

        Repo.insert_all("oauth_used_refresh", [%{digest: digest, grant_id: g.id}])
        issue(g, g.expires_at)
    end
  end

  defp replay(id) do
    Repo.delete_all(from g in "oauth_grants", where: g.id == ^id)
    :replayed
  end

  defp issue(g, deadline) do
    unless Repo.exists?(from u in active(), where: u.id == ^g.user_id),
      do: Repo.rollback(:invalid_grant)

    access = random("kloa_")
    refresh = random("klor_")
    time = now()
    ttl = min(3600, deadline - time)
    if ttl <= 0, do: Repo.rollback(:invalid_grant)

    Repo.update_all(from(row in "oauth_grants", where: row.id == ^g.id),
      set: [
        access_hash: Secret.hash(access),
        access_until: time + ttl,
        refresh_hash: Secret.hash(refresh),
        expires_at: deadline
      ]
    )

    %{
      access_token: access,
      refresh_token: refresh,
      token_type: "Bearer",
      expires_in: ttl,
      scope: g.scope
    }
  end

  def resource("kloa_" <> _ = token, scope) do
    digest = Secret.hash(token)

    result =
      Repo.one(
        from g in "oauth_grants",
          join: u in ^active(),
          on: u.id == g.user_id,
          join: a in "developer_applications",
          on: a.id == g.application_id,
          join: owner in ^active(),
          on: owner.id == a.user_id,
          where: g.access_hash == ^digest and g.access_until > ^now() and g.expires_at > ^now(),
          select: {g.scope, %{id: u.id, username: u.username, display_name: u.display_name}}
      )

    case result do
      nil ->
        {:error, :invalid_token}

      {allowed, user} ->
        if scope in String.split(allowed),
          do: {:ok, data(user, scope)},
          else: {:error, :insufficient_scope}
    end
  end

  def resource(_, _), do: {:error, :invalid_token}

  defp data(u, "identify"),
    do: %{
      id: to_string(u.id),
      username: u.username,
      global_name: u.display_name,
      discriminator: "0",
      bot: false,
      avatar: nil
    }

  defp data(u, "guilds") do
    Repo.all(
      from m in Member,
        join: g in Guild,
        on: g.id == m.guild_id,
        where: m.user_id == ^u.id and is_nil(g.deleted_at),
        order_by: g.id,
        select: {g.id, g.name}
    )
    |> Enum.map(fn {id, name} -> %{id: to_string(id), name: name} end)
  end
end
