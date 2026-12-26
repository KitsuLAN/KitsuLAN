defmodule KitsulanWeb.BotAPI do
  @moduledoc "Р414. Подмножество REST ботов, версии v1 и v10."
  import Plug.Conn
  alias Kitsulan.{BotAPI, BotMedia, BotUploads, Bots, RateLimit, Repo, Secret}
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.Store

  def init(opts), do: opts

  def call(%{method: "GET", path_info: ["api", version, "gateway", "ws"]} = conn, _)
      when version in ["v1", "v10"] do
    KitsulanWeb.BotGateway.upgrade(conn)
  end

  def call(%{method: "PUT", path_info: ["api", version, "uploads", key]} = conn, _)
      when version in ["v1", "v10"] do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with :ok <- RateLimit.allow({:bot_ip, conn.remote_ip}, 600, 60_000, 100),
         {:ok, slot} <- BotUploads.lookup(key),
         :ok <- RateLimit.hit_shared({:bot_rest, elem(slot.actor, 0)}, 50, 1000),
         {:ok, path, updated} <- KitsulanWeb.WebhookMultipart.raw(conn, slot.size) do
      case BotUploads.store(slot, path) do
        :ok -> send_resp(updated, 200, "")
        error -> failure(updated, error)
      end
    else
      {:error, ms} when is_integer(ms) -> slow(conn, ms)
      other -> failure(conn, other)
    end
    |> halt()
  end

  def call(%{path_info: ["api", version | path]} = conn, _) when version in ["v1", "v10"] do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with :ok <- RateLimit.allow({:bot_ip, conn.remote_ip}, 600, 60_000, 100),
         ["Bot " <> token] <- get_req_header(conn, "authorization"),
         {:ok, uid} <- Bots.authenticate(token),
         :ok <- RateLimit.hit_shared({:bot_rest, uid}, 50, 1000) do
      request(conn, {uid, Secret.hash(token)}, conn.method, path)
    else
      {:error, ms} when is_integer(ms) -> slow(conn, ms)
      _ -> error(conn, 401, 0, "401: Unauthorized")
    end
    |> halt()
  end

  def call(conn, _), do: conn

  defp request(conn, _, "GET", ["gateway", "bot"]) do
    json(conn, 200, %{
      url: KitsulanWeb.BotGateway.url(conn),
      shards: 1,
      session_start_limit: %{
        total: 1000,
        remaining: 1000,
        reset_after: 86_400_000,
        max_concurrency: 1
      }
    })
  end

  defp request(conn, _, "GET", ["gateway"]),
    do: json(conn, 200, %{url: KitsulanWeb.BotGateway.url(conn)})

  defp request(conn, {uid, hash}, "GET", ["oauth2", "applications", "@me"]) do
    case Bots.active(hash) do
      nil ->
        error(conn, 401, 0, "401: Unauthorized")

      app ->
        # SDK требует owner. Возвращаем публичную карточку самого бота, не личность владельца.
        json(conn, 200, %{
          id: to_string(app.application_id),
          name: app.name,
          description: "",
          icon: nil,
          flags: 0,
          bot_public: false,
          bot_require_code_grant: false,
          verify_key: "",
          owner: user(Repo.get!(User, uid))
        })
    end
  end

  defp request(conn, {uid, _}, "GET", ["users", "@me"]),
    do: json(conn, 200, user(Repo.get!(User, uid)))

  defp request(conn, actor, "GET", ["guilds", raw, "threads", "active"]) do
    with {:ok, gid} <- id(raw),
         {:ok, threads} <- BotAPI.threads(actor, gid) do
      json(conn, 200, %{threads: Enum.map(threads, &channel/1), members: []})
    else
      e -> failure(conn, e)
    end
  end

  defp request(conn, actor, "POST", ["users", "@me", "channels"]) do
    with [mime] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _} <- Plug.Conn.Utils.content_type(mime),
         {:ok, bytes, [], updated} <- body(conn, {"application", "json"}) do
      with {:ok, %{"recipient_id" => raw} = data} when map_size(data) == 1 <- Jason.decode(bytes),
           {:ok, peer} <- id(if(is_integer(raw), do: Integer.to_string(raw), else: raw)),
           {:ok, dm} <- Kitsulan.BotDirect.open(actor, peer) do
        json(updated, 200, channel(dm))
      else
        other -> failure(updated, other)
      end
    else
      _ -> failure(conn, :invalid)
    end
  end

  defp request(conn, actor, "GET", ["guilds", raw, "channels"]) do
    with {:ok, gid} <- id(raw),
         {:ok, channels} <- BotAPI.channels(actor, gid) do
      json(conn, 200, Enum.map(channels, &channel/1))
    else
      e -> failure(conn, e)
    end
  end

  defp request(conn, actor, "POST", ["channels", raw, "attachments", action])
       when action in ["complete", "abort"] do
    with {:ok, cid} <- id(raw),
         [mime] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _} <- Plug.Conn.Utils.content_type(mime),
         {:ok, bytes, [], updated} <- body(conn, {"application", "json"}) do
      with {:ok, %{"uploads" => uploads}} <- Jason.decode(bytes),
           {:ok, _} <- Kitsulan.BotUploadParts.finish(actor, cid, action, uploads) do
        if action == "abort",
          do: send_resp(updated, 204, ""),
          else:
            json(updated, 200, %{uploads: Enum.map(uploads, &Map.take(&1, ["upload_filename"]))})
      else
        other -> failure(updated, other)
      end
    else
      other -> failure(conn, other)
    end
  end

  defp request(conn, actor, "POST", ["channels", raw, "attachments"]) do
    with {:ok, cid} <- id(raw),
         [mime] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _} <- Plug.Conn.Utils.content_type(mime),
         {:ok, bytes, [], updated} <- body(conn, {"application", "json"}) do
      base =
        KitsulanWeb.BotGateway.url(conn)
        |> String.replace_prefix("ws", "http")
        |> String.replace_suffix("/gateway/ws", "")

      with {:ok, %{"attachments" => items}} <- Jason.decode(bytes),
           {:ok, slots} <- BotUploads.reserve(actor, cid, items, base) do
        json(updated, 200, %{attachments: slots})
      else
        other -> failure(updated, other)
      end
    else
      other -> failure(conn, other)
    end
  end

  defp request(conn, actor, method, ["channels", raw | tail]) do
    with {:ok, cid} <- id(raw),
         {:ok, operation, conn} <- operation(conn, method, tail, actor, cid) do
      respond(conn, actor, method, cid, operation)
    else
      {:invalid, updated} -> failure(updated, :invalid)
      e -> failure(conn, e)
    end
  end

  defp request(conn, _, _, _), do: failure(conn, :missing)

  defp respond(conn, actor, method, cid, operation) do
    with {:ok, result} <- submit(actor, cid, operation) do
      cond do
        method == "DELETE" ->
          send_resp(conn, 204, "")

        match?({:archive, _, _}, result) ->
          {:archive, threads, more} = result
          json(conn, 200, %{threads: Enum.map(threads, &channel/1), members: [], has_more: more})

        operation == :show ->
          json(conn, 200, channel(result))

        is_list(result) ->
          json(conn, 200, messages(result, elem(actor, 0)))

        method == "POST" ->
          {:post, _, nonce, _} = operation
          json(conn, 200, Map.put(hd(messages([result], elem(actor, 0))), :nonce, nonce))

        true ->
          json(conn, 200, hd(messages([result], elem(actor, 0))))
      end
    else
      e -> failure(conn, e)
    end
  end

  defp submit(actor, cid, {:post, data, _, _} = op), do: BotMedia.submit(actor, cid, op, data)
  defp submit(actor, cid, {:edit, _, data} = op), do: BotMedia.submit(actor, cid, op, data)
  defp submit(actor, cid, op), do: BotAPI.channel(actor, cid, op)

  defp operation(conn, method, path, actor, cid) when method in ["POST", "PATCH"] do
    with {:ok, mid} <- upload_target(method, path),
         [mime] <- get_req_header(conn, "content-type"),
         {:ok, type, sub, _} <- Plug.Conn.Utils.content_type(mime),
         :ok <- authorize_body(type, actor, cid, mid),
         {:ok, bytes, uploads, updated} <- body(conn, {type, sub}) do
      case content(bytes, uploads, method) do
        {:ok, data, nonce, enforce} ->
          op = if mid, do: {:edit, mid, data}, else: {:post, data, nonce, enforce}
          {:ok, op, updated}

        _ ->
          {:invalid, updated}
      end
    end
  end

  defp operation(conn, method, path, _, _) do
    with {:ok, op} <- operation(conn, method, path), do: {:ok, op, conn}
  end

  defp authorize_body("multipart", actor, cid, mid) do
    with {:ok, _} <- BotAPI.channel(actor, cid, {:upload, mid}), do: :ok
  end

  defp authorize_body(_, _, _, _), do: :ok

  defp upload_target("POST", ["messages"]), do: {:ok, nil}
  defp upload_target("PATCH", ["messages", raw]), do: id(raw)
  defp upload_target(_, _), do: :missing

  defp operation(conn, "GET", ["threads", "archived", "public"]) do
    q = URI.decode_query(conn.query_string)

    with [] <- Map.keys(q) -- ["before", "limit"],
         {:ok, n} <- id(Map.get(q, "limit", "50")),
         true <- n <= 100,
         {:ok, before, _} <-
           if(q["before"], do: DateTime.from_iso8601(q["before"]), else: {:ok, nil, 0}) do
      {:ok, {:archive, before, n}}
    else
      _ -> :invalid
    end
  end

  defp operation(_, "GET", []), do: {:ok, :show}

  defp operation(conn, "GET", ["messages"]) do
    q = URI.decode_query(conn.query_string)

    with [] <- Map.keys(q) -- ["before", "after", "limit"],
         {:ok, n} <- id(Map.get(q, "limit", "50")),
         true <- n <= 100,
         {:ok, anchor} <- cursor(q) do
      {:ok, {:read, {anchor, n}}}
    else
      _ -> :invalid
    end
  rescue
    ArgumentError -> :invalid
  end

  defp operation(_, "GET", ["messages", raw]) do
    with {:ok, id} <- id(raw), do: {:ok, {:read, {:one, id}}}
  end

  defp operation(_, "DELETE", ["messages", raw]) do
    with {:ok, id} <- id(raw), do: {:ok, {:delete, id, nil}}
  end

  defp operation(_, _, _), do: :missing

  defp cursor(%{"before" => _, "after" => _}), do: :invalid
  defp cursor(%{"after" => "0"}), do: {:ok, {:after, 0}}

  defp cursor(%{"before" => value}) do
    with {:ok, n} <- id(value), do: {:ok, {:before, n}}
  end

  defp cursor(%{"after" => value}) do
    with {:ok, n} <- id(value), do: {:ok, {:after, n}}
  end

  defp cursor(_), do: {:ok, nil}

  defp id(raw) when byte_size(raw) in 1..19 do
    case Integer.parse(raw) do
      {n, ""} when n in 1..9_223_372_036_854_775_807 ->
        if Integer.to_string(n) == raw, do: {:ok, n}, else: :invalid

      _ ->
        :invalid
    end
  end

  defp id(_), do: :invalid

  defp body(conn, {"application", "json"}) do
    case read_body(conn, length: 32768) do
      {:ok, bytes, c} -> {:ok, bytes, [], c}
      {:more, _, _} -> :large
      _ -> :invalid
    end
  end

  defp body(conn, {"multipart", "form-data"}) do
    KitsulanWeb.WebhookMultipart.read(conn)
  end

  defp body(_, _), do: :invalid

  defp content(body, uploads, method) do
    with {:ok, map} when is_map(map) <- Jason.decode(body),
         map = if(match?(%{"content" => nil}, map), do: Map.put(map, "content", ""), else: map),
         true <-
           is_binary(Map.get(map, "content", "")) and
             not String.contains?(Map.get(map, "content", ""), <<0>>),
         true <- Map.has_key?(map, "content") or Map.has_key?(map, "attachments") or uploads != [],
         [] <-
           Map.keys(map) --
             [
               "content",
               "allowed_mentions",
               "tts",
               "flags",
               "nonce",
               "enforce_nonce",
               "attachments",
               "embeds",
               "components",
               "sticker_ids"
             ],
         true <-
           Enum.all?(~w(embeds components sticker_ids), &(Map.get(map, &1, []) == [])),
         enforce when is_boolean(enforce) <- Map.get(map, "enforce_nonce", false),
         nonce = map["nonce"],
         true <-
           (is_nil(nonce) and not enforce) or
             (is_binary(nonce) and byte_size(nonce) in 1..100 and String.length(nonce) <= 25) or
             (is_integer(nonce) and nonce in 0..18_446_744_073_709_551_615),
         false <- Map.get(map, "tts", false),
         0 <- Map.get(map, "flags", 0),
         {:ok, data} <- BotMedia.parse(map, uploads, method == "PATCH") do
      {:ok, data, nonce, enforce}
    else
      :large -> :large
      {:more, _, _} -> :large
      _ -> :invalid
    end
  end

  def channel({:direct, cid, peer}),
    do: %{id: to_string(cid), type: 1, recipients: [user(peer)], last_message_id: nil}

  def channel(%Kitsulan.Threads.Thread{} = t) do
    %{
      id: to_string(t.id),
      guild_id: to_string(t.guild_id),
      parent_id: to_string(t.parent_id),
      owner_id: to_string(t.owner_id || 0),
      name: t.name,
      type: if(t.kind == :announcement, do: 10, else: 11),
      message_count: t.message_count,
      member_count: min(map_size(t.members), 50),
      total_message_sent: t.total_message_sent,
      last_message_id: if(t.last_message_id > 0, do: to_string(t.last_message_id)),
      rate_limit_per_user: div(t.slowmode_ms, 1000),
      applied_tags: Enum.map(t.applied_tags, &to_string/1),
      flags: if(t.pinned, do: 2, else: 0),
      thread_metadata: %{
        archived: t.archived,
        locked: t.locked,
        auto_archive_duration: t.auto_archive_minutes,
        archive_timestamp: t.archived_at,
        create_timestamp: t.inserted_at
      }
    }
  end

  def channel(c),
    do: %{
      id: to_string(c.id),
      guild_id: to_string(c.guild_id),
      type: Map.fetch!(%{text: 0, news: 5, forum: 15, media: 16}, c.kind),
      name: c.name,
      position: c.position,
      topic: c.topic,
      nsfw: c.nsfw,
      rate_limit_per_user: div(c.slowmode_ms, 1000)
    }

  def user(u),
    do: %{
      id: to_string(u.id),
      username: u.username,
      global_name: u.display_name,
      discriminator: "0",
      avatar: nil,
      bot: Bitwise.band(u.flags, 2) != 0
    }

  def messages(rows, uid \\ nil) do
    authors =
      rows
      |> Enum.map(& &1.author_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Store.users()
      |> Map.new(&{&1.id, user(&1)})

    for m <- rows do
      author =
        authors[m.author_id] ||
          %{
            id: to_string(get_in(m.webhook, ["id"]) || m.id),
            username: get_in(m.webhook, ["name"]) || "Channel",
            avatar: nil,
            discriminator: "0000",
            bot: true
          }

      %{
        id: to_string(m.id),
        channel_id: to_string(m.channel_id),
        author: author,
        content: m.content || "",
        timestamp: m.inserted_at,
        edited_timestamp: m.edited_at,
        tts: false,
        pinned: not is_nil(m.pinned_at),
        mention_everyone: m.mention_everyone,
        mentions: [],
        mention_roles: [],
        attachments: BotMedia.metadata(m, uid),
        embeds: [],
        type: 0,
        flags: 0
      }
    end
  end

  defp failure(conn, {:error, %{code: :permission_denied}}),
    do: error(conn, 403, 50013, "Missing Permissions")

  defp failure(conn, {:error, %{code: :rate_limited, retry_after_ms: ms}}), do: slow(conn, ms)

  defp failure(conn, {:error, %{code: :unavailable}}),
    do: error(conn, 503, 0, "Storage unavailable")

  defp failure(conn, {:error, %{code: :not_found}}), do: failure(conn, :missing)
  defp failure(conn, :missing), do: error(conn, 404, 0, "404: Not Found")
  defp failure(conn, :large), do: error(conn, 413, 40005, "Request entity too large")
  defp failure(conn, _), do: error(conn, 400, 50035, "Invalid Form Body")

  defp slow(conn, ms) do
    conn
    |> put_resp_header("retry-after", to_string(ceil(ms / 1000)))
    |> json(429, %{message: "You are being rate limited.", retry_after: ms / 1000, global: false})
  end

  defp error(conn, status, code, message), do: json(conn, status, %{code: code, message: message})

  defp json(conn, status, data),
    do:
      conn
      |> put_resp_content_type("application/json", nil)
      |> send_resp(status, Jason.encode!(data))
end
