defmodule Kitsulan.Messages.Inbox do
  @moduledoc "Личные ссылки на сообщения. Права на историю проверяются заново при чтении."
  import Ecto.Query
  alias Kitsulan.{Error, Instance, Messages, Relationships, Repo}
  alias Kitsulan.Messages.{Message, Store}

  def save(user, channel, id) do
    with {:ok, guild} <- Messages.route(channel),
         :ok <- Messages.History.authorize(guild, user, channel, id) do
      limit = Instance.settings().max_bookmarks

      Repo.transaction(fn ->
        # Одновременные сохранения одного пользователя не превышают лимит.
        Repo.query!("SELECT id FROM users WHERE id = $1 FOR NO KEY UPDATE", [user])
        rows = from b in "message_bookmarks", where: b.user_id == ^user

        cond do
          Repo.exists?(from b in rows, where: b.message_id == ^id and b.channel_id == ^channel) ->
            :ok

          Repo.aggregate(rows, :count) >= limit ->
            Repo.rollback(
              Error.new(:limit_exceeded, "достигнут предел закладок",
                reason: :bookmark_limit,
                params: %{max: limit}
              )
            )

          true ->
            %{num_rows: n} =
              Repo.query!(
                """
                INSERT INTO message_bookmarks(user_id, channel_id, message_id)
                SELECT $1, channel_id, id FROM messages WHERE channel_id = $2 AND id = $3 FOR KEY SHARE
                """,
                [user, channel, id]
              )

            if n == 0, do: Repo.rollback(Error.new(:not_found, "сообщение не найдено"))
            :ok
        end
      end)
    end
  end

  def remove(user, id) do
    Repo.delete_all(
      from b in "message_bookmarks", where: b.user_id == ^user and b.message_id == ^id
    )

    {:ok, :ok}
  end

  def ids(user) do
    Repo.all(from b in "message_bookmarks", where: b.user_id == ^user, select: b.message_id)
  end

  def bookmarks(user, opts) do
    refs =
      page(from(b in "message_bookmarks", where: b.user_id == ^user), opts.before_id, limit(opts))

    hydrate(user, refs, Messages.inbox_channels(user, refs))
  end

  # Тот же набор, что прибавил счётчик после проверки блокировок в send_message.
  def deliver!([], _, _, _, _, _), do: :ok

  def deliver!(users, guild, channel, id, at, message) do
    Repo.query!(
      """
      INSERT INTO recent_mentions(user_id, guild_id, channel_id, message_id, delivered_at, everyone, roles)
      SELECT u, $2, $3, $4, $5, $6, $7 FROM unnest($1::bigint[]) AS u
      """,
      [users, guild, channel, id, at, message.mention_everyone, message.mention_role_ids != []]
    )
  end

  def mentions(user, opts) do
    blocked = Relationships.blocked_ids(user)

    query =
      from r in "recent_mentions",
        where: r.user_id == ^user and r.delivered_at > ^cutoff(),
        where: ^(opts.guild_id == 0) or r.guild_id == ^opts.guild_id,
        where: ^(not opts.exclude_roles) or not r.roles,
        where: ^(not opts.exclude_everyone) or not r.everyone

    query =
      if blocked == [],
        do: query,
        else:
          from(r in query,
            join: m in "messages",
            on: m.channel_id == r.channel_id and m.id == r.message_id,
            where: m.author_id not in ^blocked
          )

    {refs, channels} = visible(query, user, opts.before_id, limit(opts), %{})
    hydrate(user, refs, channels)
  end

  # Скрытые каналы не занимают место на странице и не обрывают прокрутку.
  defp visible(query, user, before, n, channels) do
    rows = page(query, before, n)
    missing = Enum.reject(rows, &Map.has_key?(channels, &1.channel_id))
    channels = Map.merge(channels, Messages.inbox_channels(user, missing))
    visible = Enum.filter(rows, &visible_ref?(&1, channels))

    if length(rows) == n and length(visible) < n do
      # Исключаем уже проверенные недоступные каналы сразу, даже при остатке в одну строку.
      hidden = for row <- rows, not visible_ref?(row, channels), uniq: true, do: row.channel_id
      rest = from r in query, where: r.channel_id not in ^hidden

      {more, channels} =
        visible(rest, user, List.last(rows).message_id, n - length(visible), channels)

      {visible ++ more, channels}
    else
      {visible, channels}
    end
  end

  defp limit(%{limit: 0}), do: 50
  defp limit(opts), do: min(opts.limit, 50)

  defp page(query, before, n) do
    query = if before == 0, do: query, else: from(r in query, where: r.message_id < ^before)

    Repo.all(
      from r in query,
        order_by: [desc: r.message_id],
        limit: ^n,
        select: %{channel_id: r.channel_id, message_id: r.message_id}
    )
  end

  defp visible_ref?(ref, windows) do
    case windows[ref.channel_id] do
      nil -> false
      {_, first} -> ref.message_id >= first
    end
  end

  defp hydrate(user, refs, windows) do
    channels = Map.new(windows, fn {id, window} -> {id, window && elem(window, 0)} end)
    allowed = Enum.filter(refs, &visible_ref?(&1, windows))
    ids = Enum.map(allowed, & &1.message_id)
    channel_ids = Enum.map(allowed, & &1.channel_id)

    messages =
      Repo.all(from m in Message, where: m.channel_id in ^channel_ids and m.id in ^ids)
      |> Enum.map(fn m -> Messages.History.redact(m, elem(windows[m.channel_id], 1)) end)
      |> Store.with_reactions(user)

    replies = Store.replies(messages)
    users = messages |> Store.user_ids(replies) |> Store.users()
    members = Messages.inbox_members(channels, Enum.map(users, & &1.id))
    by_key = Map.new(messages, &{{&1.channel_id, &1.id}, &1})

    entries =
      Enum.map(refs, fn ref ->
        guild = channels[ref.channel_id]
        message = by_key[{ref.channel_id, ref.message_id}]

        people =
          if message do
            ids = Store.user_ids([message], Map.take(replies, [message.reply_to_id]))
            members |> Map.get(guild, %{}) |> Map.take(ids) |> Map.values()
          else
            []
          end

        Map.merge(ref, %{message: message, guild: guild, members: people})
      end)

    %{entries: entries, replies: replies, users: users}
  end

  def changed(user, bookmarks, dismissed) do
    Phoenix.PubSub.broadcast(
      Kitsulan.PubSub,
      "user:#{user}",
      {:inbox_changed, bookmarks, dismissed}
    )
  end

  def dismiss(user, ids) do
    {_, removed} =
      Repo.delete_all(
        from r in "recent_mentions",
          where: r.user_id == ^user and r.message_id in ^ids,
          select: r.message_id
      )

    if removed != [], do: changed(user, false, removed)

    :ok
  end

  defp cutoff, do: DateTime.add(DateTime.utc_now(), -7, :day)

  def sweep do
    {count, _} = Repo.delete_all(from r in "recent_mentions", where: r.delivered_at <= ^cutoff())
    count
  end
end
