defmodule KitsulanWeb.Bench.DbPathsTest do
  @moduledoc """
  Замер горячих путей к базе (разбор базы, `docs/REVIEW_database.md`): сколько обращений к Postgres делает
  каждый вызов RPC, сколько времени уходит в базу и сколько — на весь вызов.

      mix test --only bench test/bench/db_paths_test.exs

  Обращения считаются по телеметрии Ecto (`[:kitsulan, :repo, :query]`) из всех процессов — RPC,
  процесса сообщества, личного канала. Тест идёт в песочнице: транзакции — точки сохранения, `COMMIT` и
  `fsync` не входят. Вызов — целиком через конечную точку Phoenix, без сети.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.{Guilds, Messages, Repo, Snowflake}
  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.{ReadStates, Store}

  @moduletag :bench
  @moduletag timeout: :infinity

  @messages "kitsulan.message.v1.MessageService"
  @runs 40
  @warmup 5

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup do
    # Как в работе: кеш включён (Р311); в тестах он выключен по умолчанию.
    previous = Application.get_env(:kitsulan, Kitsulan.Cache, [])
    Application.put_env(:kitsulan, Kitsulan.Cache, enabled: true)
    Kitsulan.Cache.clear()

    on_exit(fn ->
      Application.put_env(:kitsulan, Kitsulan.Cache, previous)
      Kitsulan.Cache.clear()
    end)

    {:ok, log} = Agent.start_link(fn -> [] end)
    id = "bench-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      id,
      [:kitsulan, :repo, :query],
      fn _event, m, meta, log ->
        db = (m[:query_time] || 0) + (m[:decode_time] || 0)

        Agent.update(
          log,
          &[{meta.query, System.convert_time_unit(db, :native, :microsecond)} | &1]
        )
      end,
      log
    )

    on_exit(fn -> :telemetry.detach(id) end)
    %{log: log}
  end

  # Один путь: `fun.(i)` — вызов RPC; разогрев, затем `@runs` замеров.
  defp measure(log, name, fun, runs \\ @runs) do
    for i <- 1..@warmup, do: fun.(-i)

    samples =
      for i <- 1..runs do
        Agent.update(log, fn _ -> [] end)
        t0 = System.monotonic_time(:microsecond)
        fun.(i)
        wall = System.monotonic_time(:microsecond) - t0
        queries = Agent.get(log, &Enum.reverse/1)
        {wall, length(queries), queries |> Enum.map(&elem(&1, 1)) |> Enum.sum(), queries}
      end

    walls = Enum.map(samples, &elem(&1, 0))
    trips = Enum.map(samples, &elem(&1, 1))
    db = Enum.map(samples, &elem(&1, 2))
    {_, _, _, example} = List.last(samples)

    IO.puts(
      String.pad_trailing(name, 26) <>
        "обращений #{Enum.min(trips)}–#{Enum.max(trips)}  " <>
        "весь вызов: медиана #{median(walls)} мкс, p95 #{p95(walls)}  " <>
        "в базе: медиана #{median(db)} мкс"
    )

    for {sql, us} <- example,
        do: IO.puts("    #{String.pad_leading(to_string(us), 5)} мкс  #{shorten(sql)}")
  end

  defp median(list), do: list |> Enum.sort() |> Enum.at(div(length(list), 2))

  defp p95(list),
    do: list |> Enum.sort() |> Enum.at(min(length(list) - 1, round(length(list) * 0.95)))

  defp shorten(sql),
    do: sql |> String.replace(~r/\s+/, " ") |> String.slice(0, 150)

  defp rpc!(conn, token, method, request) do
    {:ok, response} = call(conn, @messages, method, request, token: token)
    response
  end

  test "hot paths: round trips and time in the database", %{conn: conn, log: log} = ctx do
    # История: 200 сообщений, каждое десятое — ответ, у тридцати — реакции.
    sent =
      for i <- 1..200 do
        say(conn, ctx.owner, ctx.public, "сообщение #{i} про сервер и моды").message
      end

    for {m, i} <- Enum.with_index(Enum.take(sent, -30)) do
      for emoji <- ["👍", "🔥"],
          do:
            rpc!(
              conn,
              if(rem(i, 2) == 0, do: ctx.user, else: ctx.owner),
              "AddReaction",
              %M.AddReactionRequest{
                channel_id: ctx.public,
                message_id: m.message_id,
                emoji: emoji
              }
            )
    end

    IO.puts("\n== горячие пути (#{@runs} замеров, песочница: без COMMIT)\n")

    measure(log, "отправка", fn i -> say(conn, ctx.owner, ctx.public, "замер #{i}") end)

    measure(log, "отправка: упоминание, ответ", fn i ->
      rpc!(conn, ctx.owner, "SendMessage", %M.SendMessageRequest{
        channel_id: ctx.public,
        content: "<@#{ctx.user_id}> ответ #{i}",
        reply_to_id: List.last(sent).message_id
      })
    end)

    own = Enum.take(sent, 60)

    measure(log, "правка", fn i ->
      m = Enum.at(own, rem(i + 10, 60))

      rpc!(conn, ctx.owner, "EditMessage", %M.EditMessageRequest{
        channel_id: ctx.public,
        message_id: m.message_id,
        content: "правка #{i}",
        issued_at_ms: System.system_time(:millisecond) + i + 10
      })
    end)

    measure(log, "реакция", fn i ->
      m = Enum.at(sent, i + 10)

      rpc!(conn, ctx.user, "AddReaction", %M.AddReactionRequest{
        channel_id: ctx.public,
        message_id: m.message_id,
        emoji: "🦊"
      })
    end)

    measure(
      log,
      "закреп",
      fn i ->
        rpc!(conn, ctx.owner, "PinMessage", %M.PinMessageRequest{
          channel_id: ctx.public,
          message_id: Enum.at(sent, i + 100).message_id
        })
      end,
      30
    )

    measure(log, "история (50)", fn _ ->
      rpc!(conn, ctx.user, "GetHistory", %M.GetHistoryRequest{channel_id: ctx.public, limit: 50})
    end)

    measure(log, "пачка историй (2 канала)", fn _ ->
      rpc!(conn, ctx.owner, "GetHistories", %M.GetHistoriesRequest{
        requests: [
          %M.GetHistoryRequest{channel_id: ctx.public, limit: 25},
          %M.GetHistoryRequest{channel_id: ctx.secret, limit: 25}
        ]
      })
    end)

    %{pts: pts} = say(conn, ctx.owner, ctx.public, "отметка pts")

    measure(log, "догонка (50 изменений)", fn _ ->
      rpc!(conn, ctx.user, "GetChannelChanges", %M.GetChannelChangesRequest{
        channel_id: ctx.public,
        since_pts: pts - 50,
        limit: 100
      })
    end)

    measure(log, "отметка прочтения", fn i ->
      rpc!(conn, ctx.user, "AckRead", %M.AckReadRequest{
        channel_id: ctx.public,
        message_id: Enum.at(sent, 100 + abs(i)).message_id
      })
    end)

    measure(log, "поиск (слово, сообщество)", fn _ ->
      rpc!(conn, ctx.user, "SearchMessages", %M.SearchMessagesRequest{
        scope: :SEARCH_SCOPE_GUILD,
        guild_id: ctx.guild_id,
        text: "сервер"
      })
    end)

    {:ok, %{channel: dm}} =
      call(
        conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %D.OpenDirectChannelRequest{user_id: ctx.user_id},
        token: ctx.owner
      )

    measure(log, "отправка в личный канал", fn i ->
      say(conn, ctx.owner, dm.channel_id, "личное #{i}")
    end)
  end

  # Прототип записи: то же, что транзакция `Commands.create/5` — id и pts от головы потока, строка,
  # журнал, прочитанное автора, +1 упоминание упомянутым, — одним вызовом.
  @send_function """
  CREATE FUNCTION bench_send_message(
    p_channel bigint, p_guild bigint, p_author bigint, p_candidate bigint, p_content text,
    p_nonce bigint, p_reply_to bigint, p_mentions bigint[], p_everyone boolean,
    p_notified bigint[], p_notified_read bigint[]
  ) RETURNS TABLE (message_id bigint, message_pts bigint) LANGUAGE plpgsql AS $$
  DECLARE v_id bigint; v_pts bigint; v_reply bigint;
  BEGIN
    SELECT m.id INTO v_reply FROM messages m WHERE m.channel_id = p_channel AND m.id = p_reply_to;
    INSERT INTO channel_states AS s (channel_id, pts, last_message_id, last_issued_id)
      VALUES (p_channel, 1, p_candidate, p_candidate)
      ON CONFLICT (channel_id) DO UPDATE SET pts = s.pts + 1,
        last_issued_id = GREATEST(s.last_issued_id + 1, EXCLUDED.last_issued_id),
        last_message_id = GREATEST(s.last_issued_id + 1, EXCLUDED.last_issued_id)
      RETURNING s.pts, s.last_issued_id INTO v_pts, v_id;
    INSERT INTO messages (channel_id, id, author_id, content, nonce, reply_to_id, mention_everyone,
        created_pts, inserted_at)
      VALUES (p_channel, v_id, p_author, p_content, p_nonce, v_reply, p_everyone, v_pts, now());
    INSERT INTO message_user_mentions (channel_id, message_id, user_id)
      SELECT p_channel, v_id, u FROM unnest(p_mentions) AS u;
    INSERT INTO channel_changes (channel_id, pts, op, message_ids, inserted_at)
      VALUES (p_channel, v_pts, 1, ARRAY[v_id], now());
    INSERT INTO read_states AS r (user_id, guild_id, channel_id, last_read_message_id, mention_count)
      VALUES (p_author, p_guild, p_channel, v_id, 0)
      ON CONFLICT (user_id, channel_id) DO UPDATE
        SET last_read_message_id = GREATEST(r.last_read_message_id, EXCLUDED.last_read_message_id),
            mention_count = 0;
    INSERT INTO read_states AS r (user_id, guild_id, channel_id, last_read_message_id, mention_count)
      SELECT u, p_guild, p_channel, lr, 1 FROM unnest(p_notified, p_notified_read) AS t(u, lr)
      ON CONFLICT (user_id, channel_id) DO UPDATE SET mention_count = r.mention_count + 1;
    RETURN QUERY SELECT v_id, v_pts;
  END $$
  """

  # Прототип чтения: страница истории с ответами, своими реакциями, людьми и головой потока — одним
  # вызовом, ответ — jsonb.
  @history_function """
  CREATE FUNCTION bench_history(p_channel bigint, p_viewer bigint, p_limit int) RETURNS jsonb
  LANGUAGE sql STABLE AS $$
    WITH page AS (
      SELECT m.channel_id, m.id, m.author_id, m.content, m.edited_at, m.reply_to_id, m.mention_user_ids,
             m.mention_everyone, m.reaction_emojis, m.reaction_counts, m.pinned_at, m.attachments,
             m.embeds, m.stickers, m.kind, m.inserted_at
      FROM message_views m WHERE m.channel_id = p_channel ORDER BY m.id DESC LIMIT p_limit
    ), replies AS (
      SELECT r.id, r.author_id, left(r.content, 100) AS content, cardinality(r.attachments) > 0 AS files
      FROM messages r
      WHERE r.channel_id = p_channel AND r.id IN (SELECT reply_to_id FROM page WHERE reply_to_id IS NOT NULL)
    ), mine AS (
      SELECT x.message_id, array_agg(x.emoji) AS emojis FROM message_reactions x
      WHERE x.channel_id = p_channel AND x.user_id = p_viewer AND x.message_id IN (SELECT id FROM page)
      GROUP BY x.message_id
    ), people AS (
      SELECT u.id, u.version, u.username, u.display_name, u.avatar_blake3, u.flags FROM users u
      WHERE u.id IN (SELECT author_id FROM page UNION SELECT author_id FROM replies)
    )
    SELECT jsonb_build_object(
      'messages', (SELECT jsonb_agg(to_jsonb(p) ORDER BY p.id) FROM page p),
      'replies', (SELECT jsonb_agg(to_jsonb(r)) FROM replies r),
      'mine', (SELECT jsonb_agg(to_jsonb(x)) FROM mine x),
      'users', (SELECT jsonb_agg(to_jsonb(u)) FROM people u),
      'state', (SELECT to_jsonb(s) FROM channel_states s WHERE s.channel_id = p_channel))
  $$
  """

  test "prototypes: one call instead of the transaction and the batch",
       %{conn: conn, log: log} = ctx do
    replied = say(conn, ctx.owner, ctx.public, "на это ответят").message
    for i <- 1..120, do: say(conn, ctx.user, ctx.public, "наполнение #{i}")
    Repo.query!(@send_function)
    Repo.query!(@history_function)

    {:ok, state} = Guilds.state(ctx.guild_id)
    joined = state.members[ctx.user_id].joined_at
    joined_read = ReadStates.default_last_read(joined)

    IO.puts("\n== отправка: транзакция ядра против функции (упоминание и ответ)\n")

    measure(log, "сейчас: транзакция", fn i ->
      Repo.transaction(fn ->
        {message, _pts} =
          Store.insert!(%{
            channel_id: ctx.public,
            author_id: ctx.owner_id,
            content: "<@#{ctx.user_id}> ответ #{i}",
            reply_to_id: Store.reply_to(ctx.public, replied.message_id),
            mention_user_ids: [ctx.user_id],
            mention_role_ids: [],
            mention_everyone: false,
            nonce: 0,
            attachments: [],
            stickers: []
          })

        ReadStates.mark_read!(ctx.guild_id, ctx.owner_id, ctx.public, message.id)
        ReadStates.add_mention!(ctx.guild_id, %{ctx.user_id => joined}, ctx.public)
      end)
    end)

    measure(log, "функция", fn i ->
      Repo.query!(
        "SELECT * FROM bench_send_message($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)",
        [
          ctx.public,
          ctx.guild_id,
          ctx.owner_id,
          Snowflake.next_id(),
          "<@#{ctx.user_id}> ответ #{i}",
          0,
          replied.message_id,
          [ctx.user_id],
          false,
          [ctx.user_id],
          [joined_read]
        ]
      )
    end)

    IO.puts("\n== история (50): страница ядра против функции\n")

    measure(log, "сейчас: Messages.history", fn _ ->
      {:ok, _} = Messages.history(ctx.guild_id, ctx.user_id, ctx.public, nil, 50)
    end)

    measure(log, "функция (jsonb)", fn _ ->
      Repo.query!("SELECT bench_history($1, $2, 50)", [ctx.public, ctx.user_id])
    end)
  end
end
