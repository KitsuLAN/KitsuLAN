defmodule KitsulanWeb.GatewayPresenceTest do
  @moduledoc "Ш4.3: присутствие, «печатает…», участники, счётчики, предел кадров."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp second_shared_guild(conn, ctx) do
    {:ok, %{guild: second}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Вторая"}, token: ctx.owner)

    invite = %G.CreateInviteRequest{guild_id: second.guild_id}
    {:ok, %{invite: invite}} = call(conn, @guilds, "CreateInvite", invite, token: ctx.owner)

    {:ok, _} =
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
        token: ctx.user
      )

    second.guild_id
  end

  defp presence(client, timeout \\ 2_000), do: next_ephemeral(client, :presence_updated, timeout)

  defp request_members(client, guild_id, query, nonce, user_ids \\ []) do
    request = %GW.RequestMembers{
      guild_id: guild_id,
      query: query,
      nonce: nonce,
      user_ids: user_ids
    }

    client = send_kind(client, :request_members, request)
    next_ephemeral(client, :members_chunk)
  end

  test "с телефона: все сессии человека — телефон; компьютер рядом снимает значок",
       %{port: port} = ctx do
    phone = %{client: %Kitsulan.Common.V1.ClientInfo{kind: :CLIENT_KIND_MOBILE}}
    {owner, _, _} = sync(port, ctx.owner)

    {fox_phone, _, _} = sync(port, ctx.user, :PRESENCE_STATUS_UNSPECIFIED, phone)
    {owner, %{presence: p}} = presence(owner)
    assert {p.user_id, p.status, p.mobile} == {ctx.user_id, :PRESENCE_STATUS_ONLINE, true}

    # Список участников по запросу — тоже с телефона.
    {owner, %{presences: presences}} = request_members(owner, ctx.guild_id, "", 1)
    assert %{mobile: true} = Enum.find(presences, &(&1.user_id == ctx.user_id))

    # Вторая сессия с компьютера — уже не «с телефона».
    {fox_desk, _, _} = sync(port, ctx.user)
    {owner, %{presence: p}} = presence(owner)
    assert {p.user_id, p.mobile} == {ctx.user_id, false}

    # Компьютер ушёл — снова телефон.
    Client.close(fox_desk)
    {_owner, %{presence: p}} = presence(owner)
    assert {p.user_id, p.status, p.mobile} == {ctx.user_id, :PRESENCE_STATUS_ONLINE, true}
    Client.close(fox_phone)
  end

  test "статус — один раз на пользователя при двух общих гильдиях; невидимка не видна",
       %{conn: conn, port: port} = ctx do
    second_shared_guild(conn, ctx)
    {fox, ready, _} = sync(port, ctx.user)
    assert Enum.all?(ready.guilds, &(&1.online_count == 1))

    # Невидимка: для других — как не в сети, кадра нет.
    {ghost, _, _} = sync(port, ctx.owner, :PRESENCE_STATUS_OFFLINE)
    assert {fox, :timeout} = presence(fox, 300)
    Client.close(ghost)

    {owner, _, _} = sync(port, ctx.owner)
    {fox, %{presence: p}} = presence(fox)
    assert {p.user_id, p.status} == {ctx.owner_id, :PRESENCE_STATUS_ONLINE}
    assert {fox, :timeout} = presence(fox, 300)

    owner = send_kind(owner, :update_presence, %GW.UpdatePresence{status: :PRESENCE_STATUS_IDLE})
    {fox, %{presence: p}} = presence(fox)
    assert p.status == :PRESENCE_STATUS_IDLE
    assert {fox, :timeout} = presence(fox, 300)

    # Соединение оборвалось — не в сети сразу, не через окно Resume.
    Client.close(owner)
    {_fox, %{presence: p}} = presence(fox)
    assert p.status == :PRESENCE_STATUS_OFFLINE
  end

  test "статус — последний выставленный среди подключённых устройств",
       %{port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {phone, _, _} = sync(port, ctx.owner)
    {fox, %{presence: %{status: :PRESENCE_STATUS_ONLINE}}} = presence(fox)

    {desk, _, _} = sync(port, ctx.owner, :PRESENCE_STATUS_DO_NOT_DISTURB)
    {fox, %{presence: %{status: :PRESENCE_STATUS_DO_NOT_DISTURB}}} = presence(fox)

    # Ушло последнее устройство — снова статус телефона.
    Client.close(desk)
    {fox, %{presence: %{status: :PRESENCE_STATUS_ONLINE}}} = presence(fox)

    Client.close(phone)
    {_fox, %{presence: %{status: :PRESENCE_STATUS_OFFLINE}}} = presence(fox)
  end

  test "«не в сети» — после паузы: вернулся за неё — для других ничего не менялось (Р354)",
       %{port: port} = ctx do
    previous = Application.get_env(:kitsulan, :presence_offline_grace_ms)
    Application.put_env(:kitsulan, :presence_offline_grace_ms, 500)
    on_exit(fn -> Application.put_env(:kitsulan, :presence_offline_grace_ms, previous) end)

    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)
    {fox, %{presence: %{status: :PRESENCE_STATUS_ONLINE}}} = presence(fox)

    # Обрыв и возврат за паузу — статус не мигнул.
    Client.close(owner)
    Process.sleep(100)
    assert Kitsulan.Presence.status(ctx.owner_id) == :online
    {owner, _, _} = sync(port, ctx.owner)
    Process.sleep(700)
    assert Kitsulan.Presence.status(ctx.owner_id) == :online

    # Не вернулся — «не в сети», но только после паузы.
    Client.close(owner)
    Process.sleep(100)
    assert Kitsulan.Presence.status(ctx.owner_id) == :online
    {_fox, %{presence: p}} = presence(fox)
    assert {p.user_id, p.status} == {ctx.owner_id, :PRESENCE_STATUS_OFFLINE}
    assert Kitsulan.Presence.status(ctx.owner_id) == :offline
  end

  test "отметки присутствия помечены узлом: по ним новая копия сверяется с соседями (Р355)",
       %{port: port} = ctx do
    before = Kitsulan.Presence.local_count()
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)
    {fox, %{presence: %{status: :PRESENCE_STATUS_ONLINE}}} = presence(fox)

    assert Kitsulan.Presence.local_count() == before + 2
    assert Kitsulan.Presence.count_from(node()) == Kitsulan.Presence.local_count()
    assert Kitsulan.Presence.count_from(:"kitsulan@10.0.0.9") == 0

    Client.close(owner)
    Client.close(fox)
  end

  test "статусы, изменившиеся за разрыв, приходят после Resumed", %{port: port} = ctx do
    {fox, ready, _} = sync(port, ctx.user)
    Client.close(fox)

    {owner, _, _} = sync(port, ctx.owner)

    fox = Client.connect(port)
    {fox, %GW.ServerFrame{kind: {:hello, _}}} = Client.recv(fox)
    resume = %GW.Resume{token: ctx.user, session_id: ready.session_id, last_seq: 0}
    fox = Client.send_frame(fox, %GW.ClientFrame{kind: {:resume, resume}})
    {fox, %GW.ServerFrame{kind: {:resumed, _}}} = Client.recv(fox)

    {_fox, %{presence: p}} = presence(fox)
    assert {p.user_id, p.status} == {ctx.owner_id, :PRESENCE_STATUS_ONLINE}
    Client.close(owner)
  end

  test "большая гильдия: статусы только тех, за кем следят", %{port: port} = ctx do
    Application.put_env(:kitsulan, :presence_full_guild_limit, 1)
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)
    assert {fox, :timeout} = presence(fox, 300)

    # Следить — сразу текущий статус, потом изменения.
    watch = %GW.WatchPresence{guild_id: ctx.guild_id, user_ids: [ctx.owner_id]}
    fox = send_kind(fox, :watch_presence, watch)
    {fox, %{presence: %{status: :PRESENCE_STATUS_ONLINE}}} = presence(fox)

    dnd = %GW.UpdatePresence{status: :PRESENCE_STATUS_DO_NOT_DISTURB}
    owner = send_kind(owner, :update_presence, dnd)
    {fox, %{presence: %{status: :PRESENCE_STATUS_DO_NOT_DISTURB}}} = presence(fox)

    # Пустой набор — перестать следить.
    fox = send_kind(fox, :watch_presence, %GW.WatchPresence{guild_id: ctx.guild_id})
    Process.sleep(50)
    _owner = send_kind(owner, :update_presence, %GW.UpdatePresence{status: :PRESENCE_STATUS_IDLE})
    assert {_fox, :timeout} = presence(fox, 300)
  end

  test "«печатает…»: видящим канал, без повторов, снова после сообщения",
       %{conn: conn, port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    typing = fn client, channel ->
      send_kind(client, :start_typing, %GW.StartTyping{
        guild_id: ctx.guild_id,
        channel_id: channel
      })
    end

    fox = typing.(fox, ctx.public)
    {owner, started} = next_ephemeral(owner, :typing_started)

    assert {started.user_id, started.channel_id, started.ttl_ms} ==
             {ctx.user_id, ctx.public, 8_000}

    # Повтор раньше половины срока — отброшен.
    fox = typing.(fox, ctx.public)
    assert {owner, :timeout} = next_ephemeral(owner, :typing_started, 300)

    # Отправил сообщение — следующий набор виден сразу.
    say(conn, ctx.user, ctx.public, "написал")
    Process.sleep(50)
    fox = typing.(fox, ctx.public)
    {owner, %{user_id: user_id}} = next_ephemeral(owner, :typing_started)
    assert user_id == ctx.user_id

    # В тайном канале лиса писать не может, а его «печатает…» ей не видно.
    _fox = typing.(fox, ctx.secret)
    assert {owner, :timeout} = next_ephemeral(owner, :typing_started, 300)
    _owner = typing.(owner, ctx.secret)
    assert {_fox, :timeout} = next_ephemeral(fox, :typing_started, 300)
  end

  test "RequestMembers: участники со статусами, поиск по началу, чужая гильдия — пусто",
       %{conn: conn, port: port} = ctx do
    {owner, _, _} = sync(port, ctx.owner)
    {_fox, _, _} = sync(port, ctx.user, :PRESENCE_STATUS_IDLE)

    {owner, chunk} = request_members(owner, ctx.guild_id, "", 41)
    assert chunk.nonce == 41 and chunk.done
    assert Enum.map(chunk.users, & &1.username) == ["fox", "owner"]
    assert Enum.map(chunk.members, & &1.user_id) == [ctx.user_id, ctx.owner_id]

    statuses = Map.new(chunk.presences, &{&1.user_id, &1.status})
    assert statuses[ctx.user_id] == :PRESENCE_STATUS_IDLE
    assert statuses[ctx.owner_id] == :PRESENCE_STATUS_ONLINE

    {owner, chunk} = request_members(owner, ctx.guild_id, "FO", 42)
    assert Enum.map(chunk.users, & &1.username) == ["fox"]

    # `_` — буква, а не шаблон LIKE.
    {owner, chunk} = request_members(owner, ctx.guild_id, "o_", 43)
    assert chunk.users == []

    # Конкретные люди: поиск не действует, не участник пропускается.
    {owner, chunk} = request_members(owner, ctx.guild_id, "zzz", 45, [ctx.user_id, 999_999])
    assert Enum.map(chunk.members, & &1.user_id) == [ctx.user_id]

    {:ok, %{guild: alien}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Чужая"}, token: ctx.user)

    {_owner, chunk} = request_members(owner, alien.guild_id, "", 44)
    assert {chunk.nonce, chunk.members, chunk.done} == {44, [], true}
  end

  @tag env: [guild_counts_interval_ms: 50]
  test "счётчики гильдии — мимолётно и только при изменении", %{port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    # Первым может прийти {2, 1} — до входа владельца.
    both_online = fn %GW.ServerFrame{kind: {:event, %{kind: kind}}} ->
      match?({:guild_counts_updated, %{online_count: 2}}, kind)
    end

    {fox, %GW.ServerFrame{seq: 0, kind: {:event, %{kind: {_, counts}}}}} =
      Client.recv_until(
        fox,
        &(match?(%GW.ServerFrame{kind: {:event, _}}, &1) and both_online.(&1))
      )

    assert {counts.guild_id, counts.member_count} == {ctx.guild_id, 2}

    Client.close(owner)
    {fox, %{online_count: 1}} = next_ephemeral(fox, :guild_counts_updated)
    assert {_fox, :timeout} = next_ephemeral(fox, :guild_counts_updated, 300)
  end

  test "предел кадров: сверх — RateLimited, вдвое сверх — 4006", %{port: port} = ctx do
    Application.put_env(:kitsulan, :gateway, client_frames: 3)
    {fox, _, _} = sync(port, ctx.user)
    idle = %GW.UpdatePresence{status: :PRESENCE_STATUS_IDLE}

    fox = Enum.reduce(1..4, fox, fn _, c -> send_kind(c, :update_presence, idle) end)
    {fox, %GW.ServerFrame{kind: {:rate_limited, limited}}} = Client.recv(fox)
    assert limited.retry_after_ms > 0

    # Пульс в предел не входит.
    fox = Client.send_frame(fox, %GW.ClientFrame{kind: {:heartbeat, %GW.Heartbeat{}}})
    {fox, %GW.ServerFrame{kind: {:heartbeat_ack, _}}} = Client.recv(fox)

    fox = Enum.reduce(5..7, fox, fn _, c -> send_kind(c, :update_presence, idle) end)
    {fox, %GW.ServerFrame{kind: {:rate_limited, _}}} = Client.recv(fox)
    assert {_, {:closed, 4006}} = Client.recv(fox)
  end
end
