defmodule Kitsulan.Webhooks do
  @moduledoc "Р408. Входящие текстовые вебхуки. Полный токен остаётся за пределами процесса сообщества."
  import Ecto.Query
  alias Kitsulan.{Error, Messages, RateLimit, Repo, Secret, Snowflake}
  alias Kitsulan.Guilds.Server
  alias Kitsulan.Messages.{Commands, Store}

  def manage(actor, channel, operation, id \\ 0, name \\ "") do
    token =
      if operation in [:create, :rotate],
        do: "klw_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    digest = token && Secret.hash(token)

    with {:ok, guild} when guild != 0 <- Messages.route(channel),
         {:ok, result} <-
           Server.run(
             guild,
             {__MODULE__, :change, [actor, channel, operation, id, String.trim(name), digest]}
           ) do
      {:ok, result, token}
    else
      {:ok, 0} -> missing()
      error -> error
    end
  end

  defp missing, do: {:error, Error.new(:not_found, "Вебхук не найден")}

  def change(state, actor, channel, op, id, name, digest) do
    with :ok <- Commands.require_channel(state, actor, channel, [:view_channel, :manage_webhooks]),
         %{kind: kind} when kind in [:text, :news] <- state.channels[channel] do
      q =
        from h in "incoming_webhooks",
          where: h.channel_id == ^channel,
          select: %{id: h.id, name: h.name}

      item = from h in q, where: h.id == ^id

      cond do
        op == :list ->
          {:ok, Repo.all(from h in q, order_by: h.id), state, []}

        op in [:create, :rename] and
            (String.length(name) not in 1..80 or Regex.match?(~r/[\p{Cc}\p{Zl}\p{Zp}]/u, name)) ->
          {:error, Error.invalid("name", "Имя вебхука должно содержать от 1 до 80 символов")}

        op == :create and Repo.aggregate(exclude(q, :select), :count) >= 15 ->
          {:error, Error.invalid("channel_id", "В канале уже 15 вебхуков")}

        op == :create ->
          hook = %{id: Snowflake.next_id(), name: name}

          Repo.insert_all("incoming_webhooks", [
            Map.merge(hook, %{guild_id: state.guild.id, channel_id: channel, digest: digest})
          ])

          {:ok, hook, state, []}

        true ->
          case mutate(item, op, name, digest) do
            {1, [hook]} -> {:ok, hook, state, []}
            _ -> missing()
          end
      end
    else
      {:error, _} = error -> error
      _ -> {:error, Error.invalid("channel_id", "Нужен текстовый или новостной канал")}
    end
  end

  defp mutate(q, :rename, name, _), do: Repo.update_all(q, set: [name: name])
  defp mutate(q, :rotate, _, digest), do: Repo.update_all(q, set: [digest: digest])
  defp mutate(q, :delete, _, _), do: Repo.delete_all(q)

  def execute(digest, thread, content, key) do
    case Repo.one(from h in "incoming_webhooks", where: h.digest == ^digest, select: h.guild_id) do
      nil -> missing()
      guild -> Server.run(guild, {__MODULE__, :deliver, [digest, thread, content, key]})
    end
  end

  # Проверяем хеш повторно после маршрутизации, в порядке команд сообщества.
  def deliver(state, digest, thread, content, key) do
    with %{channel_id: parent} = hook <-
           Repo.one(
             from h in "incoming_webhooks",
               where: h.digest == ^digest and h.guild_id == ^state.guild.id,
               select: %{id: h.id, name: h.name, channel_id: h.channel_id}
           ),
         %{kind: kind} when kind in [:text, :news] <- state.channels[parent],
         true <- allowed?(state, parent, thread),
         :ok <- throttle(hook.id) do
      publish(state, hook, thread, content, key)
    else
      {:error, _} = error -> error
      _ -> missing()
    end
  end

  defp publish(state, _, _, :ignore, _), do: {:ok, :ignored, state, []}

  defp publish(state, hook, thread, content, key) do
    with {:ok, text} <- Store.check_content(content, 0) do
      channel = thread || hook.channel_id

      case Repo.transaction(fn -> insert(state, hook, channel, text, key) end) do
        {:ok, {id, events}} -> {:ok, %{id: id, channel: channel}, state, events}
        {:error, error} -> {:error, error}
      end
    end
  end

  defp allowed?(_, _, nil), do: true

  defp allowed?(state, parent, id) do
    match?(
      %{parent_id: ^parent, kind: k, archived: false, locked: false}
      when k in [:public, :announcement],
      state.threads[id]
    )
  end

  defp throttle(id) do
    case RateLimit.allow({:webhook, id}, 30, 60_000, 5) do
      :ok ->
        :ok

      {:error, ms} ->
        {:error,
         Error.new(:rate_limited, "Слишком часто",
           reason: :slowmode,
           retry_after_ms: ms,
           rate_limit_scope: :channel,
           rate_limit_scope_id: id
         )}
    end
  end

  defp insert(state, hook, channel, text, key) do
    hash = key && Secret.hash(key)
    payload = Secret.hash([Integer.to_string(channel), ":", text])

    previous =
      hash &&
        Repo.one(
          from r in "webhook_receipts",
            where: r.webhook_id == ^hook.id and r.request_hash == ^hash,
            select: {r.message_id, r.payload_hash}
        )

    case previous do
      {id, ^payload} ->
        {id, []}

      nil ->
        candidate = Snowflake.next_id()

        %{rows: [[id, pts]]} =
          Repo.query!("SELECT * FROM post_webhook($1,$2,$3,$4,$5)", [
            channel,
            candidate,
            text,
            hook.id,
            hook.name
          ])

        if id != candidate, do: Snowflake.advance_past(id)

        if hash,
          do:
            Repo.insert_all("webhook_receipts", [
              %{webhook_id: hook.id, request_hash: hash, payload_hash: payload, message_id: id}
            ])

        {:ok, message} = Store.fetch(channel, id)
        {id, [{:message_created, message, pts, Commands.people(state, [message])}]}

      _ ->
        Repo.rollback(
          Error.invalid("idempotency_key", "Ключ уже использован для другого запроса")
        )
    end
  end

  def sweep do
    Repo.delete_all(from r in "webhook_receipts", where: r.inserted_at < ago(24, "hour"))
    |> elem(0)
  end
end
