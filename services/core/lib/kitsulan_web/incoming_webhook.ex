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
         {:ok, hash, field} <- path(rest),
         {:ok, thread, wait} <- query(conn.query_string),
         {:ok, key} <- key(get_req_header(conn, "idempotency-key")),
         [mime] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _} <- Plug.Conn.Utils.content_type(mime),
         {:ok, body, conn} <- read_body(conn, length: 32_768, read_length: 32_768),
         false <- String.contains?(body, <<0>>),
         {:ok, object} when is_map(object) <- Jason.decode(body),
         content when is_binary(content) <- object[field],
         false <- String.contains?(content, <<0>>),
         {:ok, result} <- Webhooks.execute(hash, thread, content, key) do
      cond do
        field == "text" ->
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

  defp path(_), do: :unknown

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
