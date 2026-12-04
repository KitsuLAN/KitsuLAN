defmodule KitsulanWeb.ThreadFlowTest do
  @moduledoc "Ветки (Р360, паритет 1.2), основа: создание, права, участники, история, шлюз."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Repo
  alias Kitsulan.Thread.V1, as: T
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"
  @threads "kitsulan.thread.v1.ThreadService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp create(conn, token, channel_id, fields) do
    request = struct(%T.CreateThreadRequest{channel_id: channel_id, name: "ветка"}, fields)
    call(conn, @threads, "CreateThread", request, token: token)
  end

  defp create!(conn, token, channel_id, fields \\ []) do
    {:ok, %{thread: thread}} = create(conn, token, channel_id, fields)
    thread
  end

  defp thread_call(conn, method, request, token),
    do: call(conn, @threads, method, request, token: token)

  defp history(conn, channel_id, token) do
    call(conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: channel_id},
      token: token
    )
  end

  defp everyone(conn, ctx, permissions) do
    request = %G.UpdateRoleRequest{
      guild_id: ctx.guild_id,
      role_id: ctx.guild_id,
      permissions: Permissions.mask(permissions)
    }

    {:ok, _} = call(conn, @guilds, "UpdateRole", request, token: ctx.owner)
  end

  # Шесть сообщений в канале, первое — от fox: оно уже не среди пяти последних.
  defp old_message(conn, ctx) do
    first = say(conn, ctx.user, ctx.public, "давнее")
    for n <- 1..5, do: say(conn, ctx.owner, ctx.public, "сообщение #{n}")
    first.message
  end

  test "новое сообщество: @everyone создаёт ветки и пишет в них, «Управлять ветками» — нет" do
    mask = Permissions.default_everyone()

    for bit <- [:create_public_threads, :create_private_threads, :send_messages_in_threads],
        do: assert(Permissions.has?(mask, bit))

    refute Permissions.has?(mask, :manage_threads)
  end

  test "ветка из сообщения: id сообщения, участники — создатель и автор, сводка у сообщения",
       %{conn: conn} = ctx do
    source = old_message(conn, ctx)

    thread =
      create!(conn, ctx.owner, ctx.public, message_id: source.message_id, name: " обсуждение ")

    assert thread.thread_id == source.message_id
    assert thread.parent_id == ctx.public
    assert thread.kind == :THREAD_KIND_PUBLIC
    assert thread.name == "обсуждение"
    assert thread.from_message
    assert thread.owner_id == ctx.owner_id
    assert thread.auto_archive_minutes == 4320
    assert thread.member_count == 2
    assert thread.self_member.interacted

    # У исходного — сводка ветки; давнее сообщение — в канале «создана ветка».
    {:ok, page} = history(conn, ctx.public, ctx.user)
    with_thread = Enum.find(page.messages, &(&1.message_id == source.message_id))
    assert with_thread.thread.thread_id == thread.thread_id
    assert with_thread.thread.name == "обсуждение"

    notice = List.last(page.messages)
    assert notice.kind == :MESSAGE_KIND_THREAD_CREATED
    assert notice.thread_notice.thread_id == thread.thread_id
    assert notice.thread_notice.name == "обсуждение"
    assert notice.author_id == ctx.owner_id

    # Автор исходного — участник: видит своё участие.
    {:ok, %{thread: seen}} =
      thread_call(conn, "GetThread", %T.GetThreadRequest{thread_id: thread.thread_id}, ctx.user)

    refute seen.self_member.interacted
    assert seen.self_member.user_id == ctx.user_id

    # Повторно из того же — нельзя.
    assert {:error, "already_exists", %{reason: :ERROR_REASON_THREAD_EXISTS}, _} =
             create(conn, ctx.owner, ctx.public, message_id: source.message_id)
  end

  test "ветка из свежего сообщения — без «создана ветка»; история ветки начинается исходным",
       %{conn: conn} = ctx do
    fresh = say(conn, ctx.user, ctx.public, "свежее").message
    thread = create!(conn, ctx.owner, ctx.public, message_id: fresh.message_id)

    {:ok, page} = history(conn, ctx.public, ctx.owner)
    refute Enum.any?(page.messages, &(&1.kind == :MESSAGE_KIND_THREAD_CREATED))

    say(conn, ctx.user, thread.thread_id, "в ветке")
    {:ok, inside} = history(conn, thread.thread_id, ctx.owner)
    assert [%{content: "в ветке"}] = inside.messages
    assert inside.thread_starter.message_id == fresh.message_id
    assert inside.thread_starter.content == "свежее"
    assert Enum.any?(inside.users, &(&1.user_id == ctx.user_id))

    # Без ветки и из обычного канала исходного нет.
    {:ok, plain} = history(conn, ctx.public, ctx.owner)
    assert plain.thread_starter == nil
  end

  test "без сообщения: публичная — «создана ветка» в канале, приватная — без него и не видна",
       %{conn: conn} = ctx do
    public = create!(conn, ctx.user, ctx.public, name: "открытая")
    assert public.kind == :THREAD_KIND_PUBLIC
    refute public.from_message
    assert public.member_count == 1

    private = create!(conn, ctx.owner, ctx.public, name: "тайная", kind: :THREAD_KIND_PRIVATE)
    assert private.kind == :THREAD_KIND_PRIVATE
    assert private.invitable

    {:ok, page} = history(conn, ctx.public, ctx.owner)

    notices =
      for m <- page.messages, m.kind == :MESSAGE_KIND_THREAD_CREATED, do: m.thread_notice.name

    assert notices == ["открытая"]

    # Приватная не видна тому, кто не участник и не модератор.
    assert {:error, "not_found", _, _} =
             thread_call(
               conn,
               "GetThread",
               %T.GetThreadRequest{thread_id: private.thread_id},
               ctx.user
             )

    assert {:error, "permission_denied", _, _} =
             call(
               conn,
               @messages,
               "SendMessage",
               %M.SendMessageRequest{channel_id: private.thread_id, content: "можно?"},
               token: ctx.user
             )

    assert {:error, "not_found", _, _} =
             thread_call(
               conn,
               "JoinThread",
               %T.JoinThreadRequest{thread_id: private.thread_id},
               ctx.user
             )
  end

  test "права создания: публичная, приватная, из сообщения — каждая своим правом",
       %{conn: conn} = ctx do
    message = say(conn, ctx.owner, ctx.public, "текст").message

    everyone(conn, ctx, [:view_channel, :read_history, :send_messages, :create_public_threads])

    assert {:error, "permission_denied", _, _} =
             create(conn, ctx.user, ctx.public, kind: :THREAD_KIND_PRIVATE)

    assert {:ok, _} = create(conn, ctx.user, ctx.public, kind: :THREAD_KIND_PUBLIC)

    everyone(conn, ctx, [:view_channel, :send_messages, :create_public_threads])

    # Из сообщения — ещё и чтение истории.
    assert {:error, "permission_denied", _, _} =
             create(conn, ctx.user, ctx.public, message_id: message.message_id)

    everyone(conn, ctx, [:view_channel, :read_history, :send_messages])

    assert {:error, "permission_denied", _, _} = create(conn, ctx.user, ctx.public, [])

    # Скрытого канала fox не видит.
    assert {:error, "permission_denied", _, _} = create(conn, ctx.user, ctx.secret, [])
  end

  test "что нельзя: ветка в ветке, в голосовом, пустое имя, ветка новостей в текстовом, срок",
       %{conn: conn} = ctx do
    thread = create!(conn, ctx.owner, ctx.public)

    assert {:error, "invalid_argument", _, _} = create(conn, ctx.owner, thread.thread_id, [])
    assert {:error, "invalid_argument", _, _} = create(conn, ctx.owner, ctx.public, name: "  ")

    assert {:error, "invalid_argument", _, _} =
             create(conn, ctx.owner, ctx.public, kind: :THREAD_KIND_ANNOUNCEMENT)

    assert {:error, "invalid_argument", _, _} =
             create(conn, ctx.owner, ctx.public, auto_archive_minutes: 30)

    assert %{auto_archive_minutes: 60} =
             create!(conn, ctx.owner, ctx.public, auto_archive_minutes: 60)

    voice = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_VOICE,
      name: "голос"
    }

    {:ok, %{channel: voice}} = call(conn, @guilds, "CreateChannel", voice, token: ctx.owner)

    assert {:error, "invalid_argument", _, _} = create(conn, ctx.owner, voice.channel_id, [])

    # Системное сообщение — не исходное.
    {:ok, page} = history(conn, ctx.public, ctx.owner)
    notice = Enum.find(page.messages, &(&1.kind == :MESSAGE_KIND_THREAD_CREATED))

    assert {:error, "invalid_argument", _, _} =
             create(conn, ctx.owner, ctx.public, message_id: notice.message_id)
  end

  test "новостной канал: ветка новостей, приватной нет", %{conn: conn} = ctx do
    news = %G.UpdateChannelRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.public,
      kind: :CHANNEL_KIND_NEWS
    }

    {:ok, _} = call(conn, @guilds, "UpdateChannel", news, token: ctx.owner)

    assert %{kind: :THREAD_KIND_ANNOUNCEMENT} = create!(conn, ctx.owner, ctx.public)

    message = say(conn, ctx.owner, ctx.public, "новость").message

    assert %{kind: :THREAD_KIND_ANNOUNCEMENT} =
             create!(conn, ctx.owner, ctx.public, message_id: message.message_id)

    assert {:error, "invalid_argument", _, _} =
             create(conn, ctx.owner, ctx.public, kind: :THREAD_KIND_PRIVATE)
  end

  test "писать в ветке — своим правом; написавший — участник; счётчики сообщений",
       %{conn: conn} = ctx do
    thread = create!(conn, ctx.owner, ctx.public)
    say(conn, ctx.user, thread.thread_id, "первое")
    say(conn, ctx.user, thread.thread_id, "второе")

    {:ok, %{thread: seen}} =
      thread_call(conn, "GetThread", %T.GetThreadRequest{thread_id: thread.thread_id}, ctx.user)

    assert seen.self_member.interacted
    assert seen.member_count == 2
    assert seen.message_count == 2
    assert seen.total_message_sent == 2
    assert seen.last_message_id > thread.thread_id

    # Без «Отправлять сообщения в ветках» — в ветке нельзя, в канале можно.
    everyone(conn, ctx, [:view_channel, :read_history, :send_messages, :create_public_threads])

    assert {:error, "permission_denied", _, _} =
             call(
               conn,
               @messages,
               "SendMessage",
               %M.SendMessageRequest{channel_id: thread.thread_id, content: "третье"},
               token: ctx.user
             )

    assert %{message: _} = say(conn, ctx.user, ctx.public, "в канал можно")

    # Удалили сообщение — счётчик меньше, «отправлено всего» — нет.
    {:ok, page} = history(conn, thread.thread_id, ctx.owner)
    ids = Enum.map(page.messages, & &1.message_id)

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: thread.thread_id, message_ids: [hd(ids)]},
        token: ctx.owner
      )

    {:ok, %{thread: after_delete}} =
      thread_call(conn, "GetThread", %T.GetThreadRequest{thread_id: thread.thread_id}, ctx.owner)

    assert after_delete.message_count == 1
    assert after_delete.total_message_sent == 2
  end

  test "участники: вступить, выйти, добавить в приватную, убрать", %{conn: conn} = ctx do
    public = create!(conn, ctx.owner, ctx.public)
    id = public.thread_id

    {:ok, _} = thread_call(conn, "JoinThread", %T.JoinThreadRequest{thread_id: id}, ctx.user)
    {:ok, _} = thread_call(conn, "JoinThread", %T.JoinThreadRequest{thread_id: id}, ctx.user)
    assert member_ids(id) == Enum.sort([ctx.owner_id, ctx.user_id])

    {:ok, _} = thread_call(conn, "LeaveThread", %T.LeaveThreadRequest{thread_id: id}, ctx.user)
    assert member_ids(id) == [ctx.owner_id]

    assert {:error, "not_found", _, _} =
             thread_call(conn, "LeaveThread", %T.LeaveThreadRequest{thread_id: id}, ctx.user)

    # Убрать из публичной — модератору веток; fox им не является.
    {:ok, _} = thread_call(conn, "JoinThread", %T.JoinThreadRequest{thread_id: id}, ctx.user)

    assert {:error, "permission_denied", _, _} =
             thread_call(
               conn,
               "RemoveThreadMember",
               %T.RemoveThreadMemberRequest{thread_id: id, user_id: ctx.owner_id},
               ctx.user
             )

    # Приватная: создатель добавляет fox — тот видит её и пишет; в ветке — «добавлен участник».
    private = create!(conn, ctx.owner, ctx.public, kind: :THREAD_KIND_PRIVATE)

    {:ok, _} =
      thread_call(
        conn,
        "AddThreadMember",
        %T.AddThreadMemberRequest{thread_id: private.thread_id, user_id: ctx.user_id},
        ctx.owner
      )

    assert %{message: _} = say(conn, ctx.user, private.thread_id, "я тут")
    {:ok, page} = history(conn, private.thread_id, ctx.user)
    added = Enum.find(page.messages, &(&1.kind == :MESSAGE_KIND_THREAD_MEMBER_ADDED))
    assert added.thread_notice.user_id == ctx.user_id
    assert added.author_id == ctx.owner_id

    # Убрал — больше не видна; в ветке — «убран участник».
    {:ok, _} =
      thread_call(
        conn,
        "RemoveThreadMember",
        %T.RemoveThreadMemberRequest{thread_id: private.thread_id, user_id: ctx.user_id},
        ctx.owner
      )

    assert {:error, "not_found", _, _} =
             thread_call(
               conn,
               "GetThread",
               %T.GetThreadRequest{thread_id: private.thread_id},
               ctx.user
             )

    {:ok, page} = history(conn, private.thread_id, ctx.owner)
    assert Enum.any?(page.messages, &(&1.kind == :MESSAGE_KIND_THREAD_MEMBER_REMOVED))

    # Без `invitable` fox не добавит владельца-модератора? Добавит: модератора добавлять можно.
    closed = create!(conn, ctx.user, ctx.public, kind: :THREAD_KIND_PRIVATE, invitable: false)
    refute closed.invitable

    assert {:ok, _} =
             thread_call(
               conn,
               "AddThreadMember",
               %T.AddThreadMemberRequest{thread_id: closed.thread_id, user_id: ctx.owner_id},
               ctx.user
             )
  end

  test "ушедший из сообщества — не участник веток", %{conn: conn} = ctx do
    thread = create!(conn, ctx.owner, ctx.public)

    {:ok, _} =
      thread_call(conn, "JoinThread", %T.JoinThreadRequest{thread_id: thread.thread_id}, ctx.user)

    {:ok, _} =
      call(conn, @guilds, "LeaveGuild", %G.LeaveGuildRequest{guild_id: ctx.guild_id},
        token: ctx.user
      )

    assert member_ids(thread.thread_id) == [ctx.owner_id]
    {:ok, state} = Guilds.state(ctx.guild_id)
    assert Map.keys(state.threads[thread.thread_id].members) == [ctx.owner_id]
  end

  test "удалён канал — ветки уходят с ним при уборке", %{conn: conn} = ctx do
    thread = create!(conn, ctx.owner, ctx.public)
    say(conn, ctx.owner, thread.thread_id, "внутри")

    {:ok, _} =
      call(
        conn,
        @guilds,
        "DeleteChannel",
        %G.DeleteChannelRequest{guild_id: ctx.guild_id, channel_id: ctx.public},
        token: ctx.owner
      )

    assert {:error, "not_found", _, _} =
             thread_call(
               conn,
               "GetThread",
               %T.GetThreadRequest{thread_id: thread.thread_id},
               ctx.owner
             )

    {:ok, state} = Guilds.state(ctx.guild_id)
    refute Map.has_key?(state.threads, thread.thread_id)

    Kitsulan.Janitor.purge_deleted()
    refute Repo.exists?(from t in Kitsulan.Threads.Thread, where: t.id == ^thread.thread_id)
    refute Repo.exists?(from s in Kitsulan.Messages.Stream, where: s.id == ^thread.thread_id)

    refute Repo.exists?(
             from m in Kitsulan.Messages.Message, where: m.channel_id == ^thread.thread_id
           )
  end

  defp member_ids(thread_id) do
    Repo.all(
      from m in Kitsulan.Threads.Member,
        where: m.thread_id == ^thread_id,
        order_by: m.user_id,
        select: m.user_id
    )
  end

  # --- Шлюз ---

  test "шлюз: снимок — свои ветки; подписка — все видимые; сообщения ветки — участникам и подписанным",
       %{conn: conn, port: port} = ctx do
    mine = create!(conn, ctx.user, ctx.public, name: "моя")
    other = create!(conn, ctx.owner, ctx.public, name: "чужая")
    private = create!(conn, ctx.owner, ctx.public, name: "тайная", kind: :THREAD_KIND_PRIVATE)

    {fox, synced, _hello} = sync(port, ctx.user)
    [guild] = synced.guilds
    assert Enum.map(guild.threads, & &1.thread_id) == [mine.thread_id]
    assert hd(guild.threads).self_member.user_id == ctx.user_id
    assert Enum.any?(synced.channel_states, &(&1.channel_id == mine.thread_id))

    # Сообщение в чужой ветке — не участнику без подписки не приходит.
    say(conn, ctx.owner, other.thread_id, "мимо")
    say(conn, ctx.owner, ctx.public, "в канал")
    {fox, %GW.ServerFrame{kind: {:event, %{kind: {:message_created, created}}}}} = next_event(fox)
    assert created.message.channel_id == ctx.public

    # Подписка: все видимые активные ветки — без приватной.
    fox =
      send_kind(fox, :subscribe_threads, %GW.SubscribeThreads{
        guild_id: ctx.guild_id,
        active: true
      })

    {fox, sync} = next_ephemeral(fox, :thread_list_sync)

    assert Enum.sort(Enum.map(sync.threads, & &1.thread_id)) ==
             Enum.sort([mine.thread_id, other.thread_id])

    refute private.thread_id in Enum.map(sync.threads, & &1.thread_id)

    # Теперь сообщения чужой ветки приходят.
    say(conn, ctx.owner, other.thread_id, "видно")
    {fox, %GW.ServerFrame{kind: {:event, %{kind: {:message_created, seen}}}}} = next_event(fox)
    assert seen.message.channel_id == other.thread_id

    # Новая ветка — подписанной сессии событием.
    fresh = create!(conn, ctx.owner, ctx.public, name: "новая")

    {fox, %GW.ServerFrame{kind: {:event, %{kind: {:thread_created, created_thread}}}}} =
      Client.recv_until(
        fox,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:thread_created, _}}}}, &1)
      )

    assert created_thread.thread.thread_id == fresh.thread_id
    assert created_thread.newly_created
    refute created_thread.thread.self_member

    # Список участников ветки по подписке и после изменения.
    fox =
      send_kind(fox, :subscribe_threads, %GW.SubscribeThreads{
        guild_id: ctx.guild_id,
        active: true,
        member_list_thread_ids: [other.thread_id]
      })

    {fox, list} = next_ephemeral(fox, :thread_member_list)
    assert list.thread_id == other.thread_id
    assert [entry] = list.members
    assert entry.thread_member.user_id == ctx.owner_id
    assert entry.member.user_id == ctx.owner_id
    assert entry.user.username == "owner"

    {:ok, _} =
      thread_call(conn, "JoinThread", %T.JoinThreadRequest{thread_id: other.thread_id}, ctx.user)

    {fox, list} = next_ephemeral(fox, :thread_member_list)

    assert Enum.sort(Enum.map(list.members, & &1.thread_member.user_id)) ==
             Enum.sort([ctx.owner_id, ctx.user_id])

    Client.close(fox)
  end

  test "шлюз: добавили в приватную — ветка, участие и участники приходят",
       %{conn: conn, port: port} = ctx do
    private = create!(conn, ctx.owner, ctx.public, kind: :THREAD_KIND_PRIVATE)
    {fox, _synced, _hello} = sync(port, ctx.user)

    {:ok, _} =
      thread_call(
        conn,
        "AddThreadMember",
        %T.AddThreadMemberRequest{thread_id: private.thread_id, user_id: ctx.user_id},
        ctx.owner
      )

    {fox, kinds} = collect(fox, 4)

    assert {:thread_created, %GW.ThreadCreated{newly_created: false} = created} =
             kinds[:thread_created]

    assert created.thread.self_member.user_id == ctx.user_id

    assert {:thread_member_updated, %{member: %{user_id: user_id}}} =
             kinds[:thread_member_updated]

    assert user_id == ctx.user_id
    assert {:thread_members_updated, %{member_count: 2}} = kinds[:thread_members_updated]

    assert {:message_created, %{message: %{kind: :MESSAGE_KIND_THREAD_MEMBER_ADDED}}} =
             kinds[:message_created]

    # Убрали — ветка уходит.
    {:ok, _} =
      thread_call(
        conn,
        "RemoveThreadMember",
        %T.RemoveThreadMemberRequest{thread_id: private.thread_id, user_id: ctx.user_id},
        ctx.owner
      )

    {_fox, %GW.ServerFrame{kind: {:event, %{kind: {:thread_deleted, deleted}}}}} =
      Client.recv_until(
        fox,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:thread_deleted, _}}}}, &1)
      )

    assert deleted.thread_id == private.thread_id
  end

  # Следующие `n` долговечных событий — по виду.
  defp collect(client, n) do
    Enum.reduce(1..n, {client, %{}}, fn _, {client, acc} ->
      {client, %GW.ServerFrame{kind: {:event, %{kind: {kind, _} = event}}}} = next_event(client)
      {client, Map.put(acc, kind, event)}
    end)
  end
end
