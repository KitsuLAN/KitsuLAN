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

  alias Kitsulan.{Messages, Repo}
  import Ecto.Query, only: [from: 2]

  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Message.V1, as: M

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

  # Шаг 5 (Р311): чтения пачкой против чтений по одному — «как раньше» воспроизведено тем же кодом
  # (история канала в цикле; собеседник, общее сообщество, блокировки и голова на каждый личный канал).
  # Статистика собрана (`ANALYZE`) — планы как на живой базе.
  test "reads: batch history and direct channels, one by one and in one query",
       %{conn: conn, log: log} = ctx do
    created =
      for i <- 1..23 do
        request = %G.CreateChannelRequest{
          guild_id: ctx.guild_id,
          kind: :CHANNEL_KIND_TEXT,
          name: "канал-#{i}"
        }

        {:ok, %{channel: channel}} =
          call(conn, "kitsulan.guild.v1.GuildService", "CreateChannel", request, token: ctx.owner)

        channel.channel_id
      end

    channels = [ctx.public, ctx.secret | created]
    for channel <- channels, i <- 1..10, do: say(conn, ctx.owner, channel, "в канале #{i}")

    {:ok, %{invite: invite}} =
      call(
        conn,
        "kitsulan.guild.v1.GuildService",
        "CreateInvite",
        %G.CreateInviteRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    peers =
      for i <- 1..10 do
        register = %Id.RegisterRequest{
          username: "peer#{i}",
          password: "пароль-собеседника-#{i}",
          instance_invite: invite.code
        }

        # Каждый — со своего адреса: регистрация ограничена по адресу.
        from_ip = %{conn | remote_ip: {10, 201, i, 1}}
        {:ok, peer} = call(from_ip, "kitsulan.identity.v1.IdentityService", "Register", register)

        {:ok, _} =
          call(
            conn,
            "kitsulan.direct.v1.DirectService",
            "OpenDirectChannel",
            %D.OpenDirectChannelRequest{user_id: peer.user.user_id},
            token: ctx.owner
          )

        peer.user.user_id
      end

    Repo.query!("ANALYZE")
    requests = Enum.map(channels, &{&1, nil, 10})

    IO.puts("\n== чтения (#{@runs} замеров)\n")

    measure(log, "пачка 25 каналов: по одному", fn _ ->
      for {channel, anchor, limit} <- requests,
          do: {:ok, _} = Messages.history(ctx.guild_id, ctx.owner_id, channel, anchor, limit)
    end)

    measure(log, "пачка 25 каналов: пачкой", fn _ ->
      {:ok, _} = Messages.histories(ctx.owner_id, requests)
    end)

    measure(log, "личные каналы (10): по одному", fn _ ->
      for p <-
            Repo.all(
              from p in Kitsulan.Direct.Participant,
                where: p.user_id == ^ctx.owner_id and p.visible
            ) do
        Repo.get!(Kitsulan.Identity.User, p.peer_id)
        Kitsulan.Direct.shared_guild?(p.user_id, p.peer_id)
        Kitsulan.Relationships.blocked_ids(p.user_id)
        Repo.get(Kitsulan.Messages.ChannelState, p.channel_id)
      end
    end)

    measure(log, "личные каналы (10): одним запросом", fn _ ->
      Kitsulan.Direct.list(ctx.owner_id)
    end)

    measure(log, "can_send (10): по одному", fn _ ->
      for peer <- peers,
          do:
            {Kitsulan.Direct.shared_guild?(ctx.owner_id, peer),
             Kitsulan.Relationships.blocked_ids(ctx.owner_id)}
    end)

    measure(log, "can_send (10): одним запросом", fn _ ->
      Kitsulan.Direct.can_send_many(ctx.owner_id, peers)
    end)
  end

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
      SELECT r.id, r.author_id, left(r.content, 100) AS content, r.has_file AS files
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

  # Отправка — уже функция базы (`send_message`, шаг 4): её меряют горячие пути выше.
  test "prototype: the history page in one jsonb call", %{log: log} = ctx do
    conn = ctx.conn
    for i <- 1..120, do: say(conn, ctx.user, ctx.public, "наполнение #{i}")
    Repo.query!(@history_function)

    IO.puts("\n== история (50): страница ядра против функции\n")

    measure(log, "сейчас: Messages.history", fn _ ->
      {:ok, _} = Messages.history(ctx.guild_id, ctx.user_id, ctx.public, nil, 50)
    end)

    measure(log, "функция (jsonb)", fn _ ->
      Repo.query!("SELECT bench_history($1, $2, 50)", [ctx.public, ctx.user_id])
    end)
  end
end
