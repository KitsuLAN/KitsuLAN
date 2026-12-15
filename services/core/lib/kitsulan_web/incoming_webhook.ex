defmodule KitsulanWeb.IncomingWebhook do
  @moduledoc "Р408. Принимаем вызов до телеметрии Phoenix. В путь для журналов и ответа секрет не попадает."
  import Plug.Conn
  alias Kitsulan.{RateLimit, Secret, Webhooks}

  def init(opts), do: opts

  def call(%{path_info: ["webhooks" | rest]} = conn, _) do
    conn =
      %{conn | request_path: "/webhooks/-", path_info: ["webhooks", "-"]}
      |> put_resp_header("cache-control", "no-store")

    with "POST" <- conn.method,
         :ok <- RateLimit.allow({:hook_ip, conn.remote_ip}, 120, 60_000, 20),
         {:ok, hash, format} <- path(rest),
         {:ok, thread, wait} <- query(conn.query_string),
         {:ok, key} <- key(get_req_header(conn, "idempotency-key")),
         [mime] <- get_req_header(conn, "content-type"),
         {:ok, ctx, content, delivery, conn} <-
           receive_payload(conn, format, hash, thread, Plug.Conn.Utils.content_type(mime)),
         {:ok, result} <- Webhooks.execute(ctx, hash, thread, content, delivery || key) do
      cond do
        result == :ignored ->
          send_resp(conn, 204, "")

        format == "text" ->
          send_resp(conn, 200, "ok")

        wait ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            200,
            Jason.encode!(%{id: to_string(result.id), channel_id: to_string(result.channel)})
          )

        true ->
          send_resp(conn, 204, "")
      end
    else
      :large -> send_resp(conn, 413, "")
      {:error, %{code: :unavailable}} -> send_resp(conn, 503, "")
      {:more, _, c} -> send_resp(c, 413, "")
      {:error, %{code: :not_found}} -> send_resp(conn, 404, "")
      {:error, %{code: :rate_limited, retry_after_ms: ms}} -> slow(conn, ms)
      {:error, ms} when is_integer(ms) -> slow(conn, ms)
      :unknown -> send_resp(conn, 404, "")
      _ -> send_resp(conn, 400, "")
    end
    |> halt()
  end

  def call(conn, _), do: conn

  defp slow(conn, ms),
    do:
      conn
      |> put_resp_header("retry-after", to_string(max(1, div(ms + 999, 1000))))
      |> send_resp(429, "")

  defp path(["klw_" <> <<_::binary-size(43)>> = token]), do: {:ok, Secret.hash(token), "content"}

  defp path(["klw_" <> <<_::binary-size(43)>> = token, "slack"]),
    do: {:ok, Secret.hash(token), "text"}

  defp path(["klw_" <> <<_::binary-size(43)>> = token, provider])
       when provider in ["github", "gitlab", "forgejo", "gitea"],
       do: {:ok, Secret.hash(token), provider}

  defp path(_), do: :unknown

  defp limit(field) when field in ["content", "text"], do: 32_768
  defp limit(_), do: 262_144

  defp receive_payload(
         conn,
         "content",
         hash,
         thread,
         {:ok, "multipart", "form-data", %{"boundary" => boundary}}
       )
       when byte_size(boundary) in 1..70 do
    with {:ok, ctx} <- Webhooks.authorize(hash, thread),
         {:ok, body, files, c} <- KitsulanWeb.WebhookMultipart.read(conn),
         {:ok, object} when is_map(object) <- Jason.decode(body),
         {:ok, input, nil} <- Kitsulan.WebhookMedia.parse(object, files) do
      {:ok, ctx, input, nil, c}
    end
  end

  defp receive_payload(conn, format, hash, thread, {:ok, "application", "json", _}) do
    with {:ok, body, c} <- read_body(conn, length: limit(format), read_length: limit(format)),
         {:ok, object} when is_map(object) <- Jason.decode(body),
         {:ok, content, delivery} <- parse(conn, format, object),
         {:ok, ctx} <- Webhooks.authorize(hash, thread) do
      {:ok, ctx, content, delivery, c}
    end
  end

  defp receive_payload(_, _, _, _, _), do: :invalid

  defp parse(_, "content", object), do: Kitsulan.WebhookMedia.parse(object, [])

  defp parse(_, "text", object) do
    case object["text"] do
      value when is_binary(value) ->
        if String.contains?(value, <<0>>), do: :invalid, else: {:ok, value, nil}

      _ ->
        :invalid
    end
  end

  defp parse(conn, provider, object), do: KitsulanWeb.GitWebhook.parse(conn, provider, object)

  defp key([]), do: {:ok, nil}
  defp key([value]) when byte_size(value) in 1..128, do: {:ok, value}
  defp key(_), do: :invalid

  defp query(raw) when byte_size(raw) <= 512 do
    params = URI.decode_query(raw)
    wait = params["wait"] == "true"

    case params["thread_id"] do
      nil ->
        {:ok, nil, wait}

      id ->
        case Integer.parse(id) do
          {n, ""} when n > 0 and n <= 9_223_372_036_854_775_807 -> {:ok, n, wait}
          _ -> :invalid
        end
    end
  end

  defp query(_), do: :invalid
end
