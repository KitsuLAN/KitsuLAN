defmodule Kitsulan.Messages.Bulk do
  @moduledoc """
  Удаление своих сообщений и модерация (Р385). Принимаем в очередь точные id
  одним снимком базы. Уход из сообщества не отменяет удаление своих сообщений.
  Модератор чистит только текущий поток с проверкой прав на каждой странице.
  """
  import Ecto.Query
  require Logger
  alias Kitsulan.{Error, Guilds, Messages, Repo}
  alias Kitsulan.Messages.{Commands, Message, Purges, Store}
  alias Kitsulan.Guilds.Server

  def request(actor, {:channel_id, id}) when id > 0 do
    with {:ok, guild} <- Messages.route(id),
         :ok <- visible(guild, actor, id) do
      enqueue(actor, %{channel: id, dms: guild == 0, guilds: [guild]})
    end
  end

  def request(actor, {:guild_id, id}) when id > 0 do
    if id in Guilds.member_guild_ids(actor),
      do: enqueue(actor, %{guilds: [id]}),
      else: {:error, Error.new(:not_found, "сообщество не найдено")}
  end

  def request(actor, {:filter, f}) do
    current = Guilds.member_guild_ids(actor)

    guilds =
      cond do
        f.former_guilds_only -> current
        not f.include_guilds -> []
        f.include_only -> Enum.filter(current, &(&1 in f.guild_ids))
        true -> current -- Enum.uniq(f.guild_ids)
      end

    with {:ok, start} <- date(f.start_ms),
         {:ok, stop} <- date(f.end_ms),
         true <- is_nil(start) or is_nil(stop) or DateTime.before?(start, stop) do
      enqueue(actor, %{
        guilds: guilds,
        former: f.former_guilds_only,
        dms: f.include_dms and not f.former_guilds_only,
        start: start,
        stop: stop
      })
    else
      _ -> {:error, Error.invalid("filter", "неверный диапазон дат")}
    end
  end

  def request(_, _), do: {:error, Error.invalid("scope", "укажите область удаления")}

  defp date(nil), do: {:ok, nil}
  defp date(ms), do: DateTime.from_unix(ms, :millisecond)

  defp visible(0, actor, id) do
    if Repo.exists?(
         from m in "direct_group_members", where: m.channel_id == ^id and m.user_id == ^actor
       ) or
         (actor != id and
            Repo.exists?(
              from p in Kitsulan.Direct.Participant,
                where: p.user_id == ^actor and p.channel_id == ^id and p.visible
            )), do: :ok, else: {:error, Error.new(:not_found, "канал не найден")}
  end

  defp visible(guild, actor, id) do
    with {:ok, _} <-
           Server.run(
             guild,
             {Kitsulan.Threads.Commands, :at,
              [id, {Messages, :access_command, [actor, id, [:view_channel]]}]}
           ),
         do: :ok
  end

  defp enqueue(actor, filter) do
    snapshot!(actor, filter)
    Purges.kick()
  end

  # Системные записи, версии релизов, звонки и личные заметки не входят в выборку.
  def snapshot!(actor, filter) do
    Repo.query!(
      """
      INSERT INTO my_message_purges(author_id, channel_id, guild_id, message_ids)
      SELECT $1, channel_id, guild_id, array_agg(id ORDER BY id)
      FROM (
        SELECT m.channel_id, m.id, coalesce(c.guild_id,t.guild_id) AS guild_id,
          (row_number() OVER (PARTITION BY m.channel_id ORDER BY m.id) - 1) / $8::int AS batch
        FROM messages m
        LEFT JOIN guild_channels c ON c.id=m.channel_id
        LEFT JOIN threads t ON t.id=m.channel_id
        LEFT JOIN direct_group_members gm ON gm.channel_id=m.channel_id AND gm.user_id=$1 AND m.id>=gm.history_floor
        LEFT JOIN direct_participants p ON p.channel_id=m.channel_id AND p.user_id=$1
        WHERE m.author_id=$1 AND m.kind=0 AND c.deleted_at IS NULL AND t.deleted_at IS NULL
          AND ($2::bigint IS NULL OR m.channel_id=$2 OR t.parent_id=$2)
          AND ((coalesce(c.guild_id,t.guild_id) IS NOT NULL AND
            (coalesce(c.guild_id,t.guild_id) = ANY($3::bigint[])) <> $4::boolean)
            OR ($5::boolean AND (gm.user_id IS NOT NULL OR (p.user_id <> p.peer_id AND p.visible))))
          AND ($6::timestamptz IS NULL OR m.inserted_at >= $6)
          AND ($7::timestamptz IS NULL OR m.inserted_at < $7)
      ) selected GROUP BY channel_id, guild_id, batch
      """,
      [
        actor,
        filter[:channel],
        filter.guilds,
        filter[:former] || false,
        filter[:dms] || false,
        filter[:start],
        filter[:stop],
        Store.max_delete()
      ]
    )
  end

  def drain do
    jobs =
      Repo.all(
        from j in "my_message_purges",
          where: j.retry_at <= fragment("now()"),
          order_by: j.id,
          limit: 50,
          select: {j.id, j.author_id, j.guild_id, j.channel_id, j.message_ids}
      )

    Enum.each(jobs, &process/1)
    if length(jobs) == 50, do: Purges.kick()
  end

  defp process({id, actor, guild, channel, ids}) do
    result =
      if guild do
        Server.run(
          guild,
          {Kitsulan.Threads.Commands, :at,
           [channel, {Commands, :delete_own, [actor, channel, ids]}]}
        )
      else
        Messages.delete_messages(0, actor, channel, ids)
      end

    case result do
      {:ok, _} ->
        Repo.delete_all(from j in "my_message_purges", where: j.id == ^id)

      {:error, error} ->
        retry_later(id, inspect(error))
    end
  rescue
    error ->
      retry_later(id, Exception.message(error))
  end

  defp retry_later(id, reason) do
    Logger.warning("очередь удаления #{id}: #{reason}")

    Repo.query!(
      "UPDATE my_message_purges SET retry_at = now() + interval '30 seconds' WHERE id = $1",
      [id]
    )
  end

  def clear(actor, %{channel_id: id, range: range, before_id: before, include_pinned: pins}) do
    with {:ok, limit} <- page_size(range, before),
         {:ok, guild} <- Messages.route(id),
         true <- guild != 0 do
      Server.run(
        guild,
        {Kitsulan.Threads.Commands, :at,
         [id, {Commands, :clear, [actor, id, limit, before, pins]}]}
      )
    else
      false -> {:error, Error.new(:permission_denied, "личный канал нельзя очистить")}
      error -> error
    end
  end

  defp page_size({:latest, n}, 0) when n in 1..100, do: {:ok, n}
  defp page_size({:all, true}, _), do: {:ok, :all}

  defp page_size(_, _),
    do: {:error, Error.invalid("range", "укажите 1–100 сообщений или всю историю")}

  def page(channel, limit, before) do
    count = if limit == :all, do: Store.max_delete(), else: limit

    rows =
      Repo.all(
        from m in Message,
          where: m.channel_id == ^channel,
          where: ^(before == 0) or m.id < ^before,
          order_by: [desc: m.id],
          limit: ^(count + 1),
          select: %{
            id: m.id,
            kind: m.kind,
            pinned_at: m.pinned_at,
            published_at: m.published_at,
            inserted_at: m.inserted_at,
            has_text: m.content != ""
          }
      )

    page = Enum.take(rows, count)
    next = if limit == :all and length(rows) > count, do: List.last(page).id, else: 0
    {page, next}
  end
end
