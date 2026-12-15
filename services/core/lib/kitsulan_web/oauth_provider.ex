defmodule KitsulanWeb.OAuthProvider do
  @moduledoc "Публичные методы OAuth2. Управление и подтверждение — через IdentityService."
  @behaviour Plug
  import Plug.Conn
  alias Kitsulan.{OAuth, RateLimit}

  def init(opts), do: opts

  def call(%{path_info: ["api", v | path]} = conn, _) when v in ["v1", "v10"] do
    case {path, conn.method, get_req_header(conn, "authorization")} do
      {["oauth2", "token"], _, _} -> serve(conn, :token)
      {["oauth2", "token", "revoke"], _, _} -> serve(conn, :revoke)
      {["users", "@me"], "OPTIONS", _} -> serve(conn, "identify")
      {["users", "@me", "guilds"], "OPTIONS", _} -> serve(conn, "guilds")
      {["users", "@me"], _, ["Bearer " <> _]} -> serve(conn, "identify")
      {["users", "@me", "guilds"], _, ["Bearer " <> _]} -> serve(conn, "guilds")
      _ -> conn
    end
  end

  def call(conn, _), do: conn

  defp serve(conn, op) do
    conn =
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("pragma", "no-cache")
      |> put_resp_header("access-control-allow-origin", "*")
      |> put_resp_header("access-control-allow-headers", "authorization, content-type")
      |> put_resp_header("access-control-allow-methods", "GET, POST, OPTIONS")

    case RateLimit.allow({:oauth_ip, conn.remote_ip}, 240, 60_000, 50) do
      :ok -> respond(conn, request(conn, op))
      _ -> json(conn, 429, %{error: "temporarily_unavailable"})
    end
  end

  defp request(%{method: "OPTIONS"}, _), do: {:ok, :ok}

  defp request(%{method: "GET"} = conn, scope) when is_binary(scope) do
    ["Bearer " <> token] = get_req_header(conn, "authorization")
    OAuth.resource(token, scope)
  end

  defp request(%{method: "POST"} = conn, op) when op in [:token, :revoke] do
    with [type] <- get_req_header(conn, "content-type"),
         ["application/x-www-form-urlencoded" | _] <- String.split(type, ";"),
         {:ok, body, _} <- read_body(conn, length: 8192),
         %{} = p <- OAuth.form(body),
         true <- op != :revoke or is_binary(p["token"]),
         %{} = params <- credentials(get_req_header(conn, "authorization"), p) do
      OAuth.exchange(params, op == :revoke)
    else
      _ -> {:error, :invalid_request}
    end
  end

  defp request(_, _), do: {:error, :invalid_request}

  defp credentials([], p), do: p

  defp credentials(["Basic " <> encoded], p) do
    with nil <- p["client_secret"],
         {:ok, pair} <- Base.decode64(encoded),
         [id, secret] <- :binary.split(pair, ":"),
         true <- p["client_id"] in [nil, id] do
      Map.merge(p, %{"client_id" => id, "client_secret" => secret})
    else
      _ -> nil
    end
  end

  defp credentials(_, _), do: nil

  defp respond(conn, {:ok, :ok}), do: conn |> send_resp(200, "") |> halt()
  defp respond(conn, {:ok, data}), do: json(conn, 200, data)

  defp respond(conn, {:error, :invalid_client}),
    do: json(put_resp_header(conn, "www-authenticate", "Basic"), 401, %{error: :invalid_client})

  defp respond(conn, {:error, :invalid_token}),
    do: json(put_resp_header(conn, "www-authenticate", "Bearer"), 401, %{error: :invalid_token})

  defp respond(conn, {:error, :insufficient_scope}),
    do: json(conn, 403, %{error: :insufficient_scope})

  defp respond(conn, {:error, error}), do: json(conn, 400, %{error: error})

  defp json(conn, status, data),
    do:
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(status, Jason.encode!(data))
      |> halt()
end
