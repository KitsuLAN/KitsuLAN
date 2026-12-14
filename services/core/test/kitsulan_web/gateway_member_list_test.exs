defmodule KitsulanWeb.GatewayMemberListTest do
  @moduledoc "Ш5.2в, часть 5 (Р76): серверный список участников и поиск по участникам."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds
  alias Kitsulan.Guilds.{MemberList, Permissions}
  alias Kitsulan.Identity.V1, as: Id
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # --- Мир побольше ---

  defp guild_call(conn, method, request, token),
    do: call(conn, @guilds, method, request, token: token)

  defp join(conn, ctx, username, display_name \\ "") do
    invite = %G.CreateInviteRequest{guild_id: ctx.guild_id}
    {:ok, %{invite: %{code: code}}} = guild_call(conn, "CreateInvite", invite, ctx.owner)

    register = %Id.RegisterRequest{
      username: username,
      password: "пароль-#{username}",
      display_name: display_name,
      instance_invite: code
    }

    {:ok, user} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)
    {user.session.token, user.user.user_id}
  end

  defp hoisted_role(conn, ctx, name) do
    create = %G.CreateRoleRequest{guild_id: ctx.guild_id, name: name}
    {:ok, %{role: role}} = guild_call(conn, "CreateRole", create, ctx.owner)
    update = %G.UpdateRoleRequest{guild_id: ctx.guild_id, role_id: role.role_id, hoist: true}
    {:ok, _} = guild_call(conn, "UpdateRole", update, ctx.owner)
    role.role_id
  end

  defp update_member(conn, ctx, user_id, fields) do
    request = struct(%G.UpdateMemberRequest{guild_id: ctx.guild_id, user_id: user_id}, fields)
    {:ok, _} = guild_call(conn, "UpdateMember", request, ctx.owner)
  end

  # Шестеро: owner и fox из мира; ann («Яна»), bob (ник «аист»), dan («дан»),
  # zed. Поднятые роли: «Совет» у владельца, «Стража» у fox и ann.
  defp crowd(conn, ctx) do
    {_ann_token, ann} = join(conn, ctx, "ann", "Яна")
    {_bob_token, bob} = join(conn, ctx, "bob")
    {_dan_token, dan} = join(conn, ctx, "dan", "дан")
    {zed_token, zed} = join(conn, ctx, "zed")

    council = hoisted_role(conn, ctx, "Совет")
    guard = hoisted_role(conn, ctx, "Стража")

    update_member(conn, ctx, ctx.owner_id, replace_roles: true, role_ids: [council])
    update_member(conn, ctx, ctx.user_id, replace_roles: true, role_ids: [guard])
    update_member(conn, ctx, ann, replace_roles: true, role_ids: [guard])
    update_member(conn, ctx, bob, nickname: "аист")

    %{
      ann: ann,
      bob: bob,
      dan: dan,
      zed: zed,
      zed_token: zed_token,
      council: council,
      guard: guard
    }
  end

  # --- Подписка и строки ---

  defp subscribe(client, ctx, channel_id, ranges, row_ops \\ false) do
    frame = %GW.SubscribeMemberList{
      guild_id: ctx.guild_id,
      channel_id: channel_id,
      ranges: for({first, last} <- ranges, do: %GW.RowRange{start: first, end: last}),
      row_ops: row_ops
    }

    send_kind(client, :subscribe_member_list, frame)
  end

  defp update(client, timeout \\ 2_000), do: next_ephemeral(client, :member_list_update, timeout)

  defp group({:role, role_id}),
    do: %GW.MemberListGroup{kind: :MEMBER_LIST_GROUP_KIND_ROLE, role_id: role_id}

  defp group(:online), do: %GW.MemberListGroup{kind: :MEMBER_LIST_GROUP_KIND_ONLINE}
  defp group(:offline), do: %GW.MemberListGroup{kind: :MEMBER_LIST_GROUP_KIND_OFFLINE}

  defp group_name(%GW.MemberListGroup{kind: :MEMBER_LIST_GROUP_KIND_ROLE, role_id: id}),
    do: {:role, id}

  defp group_name(%GW.MemberListGroup{kind: :MEMBER_LIST_GROUP_KIND_ONLINE}), do: :online
  defp group_name(%GW.MemberListGroup{kind: :MEMBER_LIST_GROUP_KIND_OFFLINE}), do: :offline

  # Строки синка: заголовок — {:group, группа, число}, участник — имя пользователя.
  defp rows(%GW.MemberListSync{rows: rows}) do
    Enum.map(rows, fn
      %GW.MemberListRow{kind: {:group, g}} -> {:group, group_name(g), g.count}
      %GW.MemberListRow{kind: {:member, m}} -> m.user.username
    end)
  end

  defp statuses(%GW.MemberListUpdate{syncs: syncs}) do
    for sync <- syncs,
        %GW.MemberListRow{kind: {:member, m}} <- sync.rows,
        into: %{},
        do: {m.user.username, m.status}
  end

  defp lists, do: DynamicSupervisor.which_children(Guilds.MemberLists)

  # Тестовый процесс — «сессия» для Presence: статус без шлюза.
  defp fake_session do
    spawn(fn ->
      receive do
        :stop -> :ok
      end
    end)
  end

  # --- Тесты ---

  test "участник с двумя ролями переходит в верхнюю группу при перестановке и сбросе",
       %{conn: conn, port: port} = ctx do
    high = hoisted_role(conn, ctx, "Совет")
    low = hoisted_role(conn, ctx, "Стража")
    update_member(conn, ctx, ctx.user_id, replace_roles: true, role_ids: [high, low])
    {_fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])

    check_group = fn client, role ->
      {client, %{syncs: [window]}} = update(client)
      assert [{:group, {:role, ^role}, 1}, "fox" | _] = rows(window)
      client
    end

    owner = check_group.(owner, high)

    set = %G.SetRoleHoistPositionsRequest{
      guild_id: ctx.guild_id,
      positions: [
        %G.RoleHoistPosition{role_id: low, hoist_position: 2},
        %G.RoleHoistPosition{role_id: high, hoist_position: 1}
      ]
    }

    {:ok, _} = guild_call(conn, "SetRoleHoistPositions", set, ctx.owner)
    owner = check_group.(owner, low)
    reset = %G.ResetRoleHoistPositionsRequest{guild_id: ctx.guild_id}
    {:ok, _} = guild_call(conn, "ResetRoleHoistPositions", reset, ctx.owner)
    check_group.(owner, high)
  end

  test "группы: поднятые роли по позиции (только в сети), «в сети», «не в сети»; имя без регистра",
       %{conn: conn, port: port} = ctx do
    people = crowd(conn, ctx)
    {:ok, state} = Guilds.state(ctx.guild_id)
    assert state.roles[people.council].position > state.roles[people.guard].position

    # Слушатель входит последним: кадры чужих входов тестовый клиент
    # возвращает в конец ящика, и порядок кадров сокета может сбиться.
    {_fox, _, _} = sync(port, ctx.user)
    {_zed, _, _} = sync(port, people.zed_token)
    {owner, _, _} = sync(port, ctx.owner)

    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {_owner, update} = update(owner)

    assert update.guild_id == ctx.guild_id
    assert update.channel_id == ctx.public
    assert {update.member_count, update.online_count} == {6, 3}

    assert update.groups == [
             %{group({:role, people.council}) | count: 1},
             %{group({:role, people.guard}) | count: 1},
             %{group(:online) | count: 1},
             %{group(:offline) | count: 3}
           ]

    # ann со «Стражей» не в сети — в «не в сети»; «аист» (ник) раньше «Яна»,
    # хотя заглавная Я в Unicode раньше строчной а.
    assert [%GW.MemberListSync{range: %GW.RowRange{start: 0, end: 99}} = sync] = update.syncs

    assert rows(sync) == [
             {:group, {:role, people.council}, 1},
             "owner",
             {:group, {:role, people.guard}, 1},
             "fox",
             {:group, :online, 1},
             "zed",
             {:group, :offline, 3},
             "bob",
             "dan",
             "ann"
           ]

    assert statuses(update)["fox"] == :PRESENCE_STATUS_ONLINE
    assert statuses(update)["ann"] == :PRESENCE_STATUS_OFFLINE
  end

  @tag env: [gateway: [member_list_offline_limit: 5]]
  test "в гильдии больше предела группы «не в сети» нет, счётчики — все",
       %{conn: conn, port: port} = ctx do
    people = crowd(conn, ctx)
    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {_owner, update} = update(owner)

    assert {update.member_count, update.online_count} == {6, 1}
    assert update.groups == [%{group({:role, people.council}) | count: 1}]
    assert [sync] = update.syncs
    assert rows(sync) == [{:group, {:role, people.council}, 1}, "owner"]
  end

  @tag env: [gateway: [member_list_offline_limit: 6]]
  test "на пределе группа «не в сети» остаётся", %{conn: conn, port: port} = ctx do
    crowd(conn, ctx)
    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {_owner, update} = update(owner)
    assert %{group(:offline) | count: 5} in update.groups
  end

  test "видимость по каналу; каналы с равными правилами делят список; смена прав переносит подписку",
       %{conn: conn, port: port} = ctx do
    people = crowd(conn, ctx)

    # Кому канал не виден — подписки нет.
    {fox, _, _} = sync(port, ctx.user)
    fox = subscribe(fox, ctx, ctx.secret, [{0, 99}])
    assert {_fox, :timeout} = update(fox, 300)

    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {owner, open} = update(owner)

    # Ещё один канал без переопределений — тот же список.
    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_TEXT,
      name: "ещё"
    }

    {:ok, %{channel: more}} = guild_call(conn, "CreateChannel", create, ctx.owner)
    owner = subscribe(owner, ctx, more.channel_id, [{0, 99}])
    {owner, same} = update(owner)
    assert same.list_id == open.list_id
    assert same.channel_id == more.channel_id
    assert length(lists()) == 1

    # #тайный закрыт для @everyone: в списке только владелец.
    owner = subscribe(owner, ctx, ctx.secret, [{0, 99}])
    {owner, secret} = update(owner)
    assert secret.list_id != open.list_id
    assert secret.member_count == 1
    assert [sync] = secret.syncs
    assert rows(sync) == [{:group, {:role, people.council}, 1}, "owner"]

    # «Страже» открыли #тайный — список другой, приходит целиком.
    allow = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.secret,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: people.guard,
        allow: Permissions.mask([:view_channel])
      }
    }

    {:ok, _} = guild_call(conn, "SetPermissionOverwrite", allow, ctx.owner)
    {_owner, moved} = update(owner)
    assert moved.list_id not in [secret.list_id, open.list_id]
    assert moved.channel_id == ctx.secret
    assert [sync] = moved.syncs

    assert rows(sync) == [
             {:group, {:role, people.council}, 1},
             "owner",
             {:group, {:role, people.guard}, 1},
             "fox",
             {:group, :offline, 1},
             "ann"
           ]
  end

  test "присутствие переносит между группами; изменения — одной пачкой не чаще 500 мс",
       %{conn: conn, port: port} = ctx do
    people = crowd(conn, ctx)
    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {owner, first} = update(owner)
    assert first.online_count == 1
    assert statuses(first)["zed"] == :PRESENCE_STATUS_OFFLINE

    # Два изменения подряд — одно обновление с последним.
    session = fake_session()
    :ok = Kitsulan.Presence.set(people.zed, session, :online)
    :ok = Kitsulan.Presence.set(people.zed, session, :idle)
    started = System.monotonic_time(:millisecond)

    {owner, second} = update(owner)
    assert System.monotonic_time(:millisecond) - started >= 300
    assert second.online_count == 2
    assert %{group(:online) | count: 1} in second.groups
    assert statuses(second)["zed"] == :PRESENCE_STATUS_IDLE
    assert {owner, :timeout} = update(owner, 700)

    # Ушёл — обратно в «не в сети».
    send(session, :stop)
    {_owner, third} = update(owner)
    assert third.online_count == 1
    refute Enum.any?(third.groups, &(&1.kind == :MEMBER_LIST_GROUP_KIND_ONLINE))
    assert statuses(third)["zed"] == :PRESENCE_STATUS_OFFLINE
  end

  test "вступивший в сети — сразу в «в сети», без смены статуса",
       %{conn: conn, port: port} = ctx do
    # Учётная запись вне сообщества: вошла по инвайту и вышла.
    {eve_token, eve} = join(conn, ctx, "eve")
    leave = %G.LeaveGuildRequest{guild_id: ctx.guild_id}
    {:ok, _} = guild_call(conn, "LeaveGuild", leave, eve_token)

    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {owner, first} = update(owner)
    refute Map.has_key?(statuses(first), "eve")

    # В сети до вступления: присутствие не-участника список не принимает.
    :ok = Kitsulan.Presence.set(eve, fake_session(), :online)
    invite = %G.CreateInviteRequest{guild_id: ctx.guild_id}
    {:ok, %{invite: %{code: code}}} = guild_call(conn, "CreateInvite", invite, ctx.owner)
    {:ok, _} = guild_call(conn, "JoinByInvite", %G.JoinByInviteRequest{code: code}, eve_token)

    {_owner, second} = update(owner)
    assert second.online_count == first.online_count + 1
    assert statuses(second)["eve"] == :PRESENCE_STATUS_ONLINE
  end

  test "статус-текст (Р293) доходит строкой списка и без смены статуса",
       %{conn: conn, port: port} = ctx do
    people = crowd(conn, ctx)
    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {owner, _first} = update(owner)

    session = fake_session()
    :ok = Kitsulan.Presence.set(people.zed, session, :online)
    {owner, _online} = update(owner)

    status = %{text: "в шахте", emoji: "⛏️", expires_at_ms: 0}
    :ok = Kitsulan.Presence.put_custom_status(people.zed, {status, 1})
    {owner, changed} = update(owner)

    assert [%GW.MemberListMember{status: :PRESENCE_STATUS_ONLINE} = zed] =
             for(
               sync <- changed.syncs,
               %GW.MemberListRow{kind: {:member, m}} <- sync.rows,
               m.user.username == "zed",
               do: m
             )

    assert {zed.custom_status.text, zed.custom_status.emoji} == {"в шахте", "⛏️"}

    # Старая версия настроек не перебивает новую.
    :ok = Kitsulan.Presence.put_custom_status(people.zed, {nil, 0})
    assert {owner, :timeout} = update(owner, 700)
    assert {:online, false, ^status} = Kitsulan.Presence.current(people.zed)

    send(session, :stop)
    {_owner, _offline} = update(owner)
  end

  test "диапазоны: только запрошенные строки; уже присланные без изменений не повторяются",
       %{conn: conn, port: port} = ctx do
    crowd(conn, ctx)
    {owner, _, _} = sync(port, ctx.owner)

    owner = subscribe(owner, ctx, ctx.public, [{0, 1}])
    {owner, first} = update(owner)
    assert [%{range: %{start: 0, end: 1}} = sync] = first.syncs
    assert length(sync.rows) == 2

    # Добавился диапазон — приходит только он.
    owner = subscribe(owner, ctx, ctx.public, [{0, 1}, {2, 4}])
    {owner, second} = update(owner)
    assert [%{range: %{start: 2, end: 4}} = sync] = second.syncs
    assert length(sync.rows) == 3

    # Та же подписка — ничего; за концом списка — пустой синк.
    owner = subscribe(owner, ctx, ctx.public, [{0, 1}, {2, 4}])
    assert {owner, :timeout} = update(owner, 300)
    owner = subscribe(owner, ctx, ctx.public, [{0, 1}, {200, 210}])
    {_owner, third} = update(owner)
    assert [%{range: %{start: 200, end: 210}, rows: []}] = third.syncs
  end

  test "диапазоны из кадра: до трёх, до 100 строк, без перевёрнутых и повторов" do
    frame = [{300, 399}, {0, 500}, {5, 1}, {0, 500}, {600, 610}, {700, 710}]
    assert MemberList.ranges(frame) == [{0, 99}, {300, 399}, {600, 610}]

    assert MemberList.ranges([{200_000, 200_001}]) == []
  end

  @tag env: [member_list_idle_ms: 100]
  test "без подписчиков список останавливается; отписка и уход сессии", %{port: port} = ctx do
    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {owner, _} = update(owner)
    assert [_] = lists()

    owner = subscribe(owner, ctx, ctx.public, [])
    Process.sleep(300)
    assert lists() == []

    # Сессия ушла насовсем — тоже.
    {fox, ready, _} = sync(port, ctx.user)
    fox = subscribe(fox, ctx, ctx.public, [{0, 99}])
    {fox, _} = update(fox)
    assert [_] = lists()
    [{session, _}] = Registry.lookup(KitsulanWeb.Gateway.Registry, ready.session_id)
    Client.close(fox)
    GenServer.stop(session)
    Process.sleep(300)
    assert lists() == []
    Client.close(owner)
  end

  test "пропущенное без соединения — после Resume подписка приходит целиком",
       %{conn: conn, port: port} = ctx do
    people = crowd(conn, ctx)
    {owner, ready, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {owner, _} = update(owner)
    Client.close(owner)

    # Без соединения zed вошёл — обновление ушло в никуда.
    {zed, _, _} = sync(port, people.zed_token)
    Process.sleep(700)

    owner = Client.connect(port)
    {owner, %GW.ServerFrame{kind: {:hello, _}}} = Client.recv(owner)
    resume = %GW.Resume{token: ctx.owner, session_id: ready.session_id, last_seq: 0}
    owner = Client.send_frame(owner, %GW.ClientFrame{kind: {:resume, resume}})
    {owner, %GW.ServerFrame{kind: {:resumed, _}}} = Client.recv(owner)

    owner = subscribe(owner, ctx, ctx.public, [{0, 99}])
    {_owner, update} = update(owner)
    assert statuses(update)["zed"] == :PRESENCE_STATUS_ONLINE
    Client.close(zed)
  end

  # --- Построчно (Р372) ---

  # Окно клиента с `row_ops` — как `MemberListOrdered` у Fluxer: изменения по
  # порядку, потом синки; строки вне диапазонов и за концом списка (по
  # группам) отбрасываются. Строка — заголовок или {имя, статус, ник}.
  defp apply_frame(window, %GW.MemberListUpdate{} = update) do
    entries =
      if update.base == nil do
        %{}
      else
        assert window.version == update.base
        window.entries
      end

    entries = Enum.reduce(update.ops, entries, &apply_op/2)

    entries =
      Enum.reduce(update.syncs, entries, fn %{range: %{start: first, end: last}} = sync,
                                            entries ->
        entries = Map.reject(entries, fn {i, _} -> i >= first and i <= last end)

        sync.rows
        |> Enum.with_index(first)
        |> Enum.reduce(entries, fn {row, i}, entries -> Map.put(entries, i, row_name(row)) end)
      end)

    ranges = for r <- update.ranges, do: {r.start, r.end}
    count = Enum.sum(for g <- update.groups, do: g.count + 1)

    entries =
      Map.filter(entries, fn {i, _} ->
        i < count and Enum.any?(ranges, fn {first, last} -> i >= first and i <= last end)
      end)

    %{version: update.version, entries: entries}
  end

  defp apply_op(%GW.MemberListOp{index: i, op: {:insert, row}}, entries) do
    entries
    |> Map.new(fn {at, row} -> {if(at >= i, do: at + 1, else: at), row} end)
    |> Map.put(i, row_name(row))
  end

  defp apply_op(%GW.MemberListOp{index: i, op: {:update, row}}, entries),
    do: Map.put(entries, i, row_name(row))

  defp apply_op(%GW.MemberListOp{index: i, op: {:delete, true}}, entries) do
    entries
    |> Map.delete(i)
    |> Map.new(fn {at, row} -> {if(at > i, do: at - 1, else: at), row} end)
  end

  defp row_name(%GW.MemberListRow{kind: {:group, g}}), do: {:group, group_name(g), g.count}

  defp row_name(%GW.MemberListRow{kind: {:member, m}}),
    do: {m.user.username, m.status, m.member.nickname}

  defp row_name(%GW.MemberListRow{kind: nil}), do: nil

  # Ждать кадр окна целиком (без `base`): изменения, пришедшие раньше, пропустить.
  defp full_update(client) do
    case update(client) do
      {client, %GW.MemberListUpdate{base: nil} = update} -> {client, update}
      {client, %GW.MemberListUpdate{}} -> full_update(client)
    end
  end

  test "построчно: окно целиком с версией, дальше — несколько строк, а не диапазон",
       %{conn: conn, port: port} = ctx do
    people = crowd(conn, ctx)
    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}], true)
    {owner, first} = update(owner)

    assert first.base == nil
    assert first.version > 0
    assert first.ranges == [%GW.RowRange{start: 0, end: 99}]

    # Владелец в сети, остальные пятеро — нет: «Совет», «не в сети».
    assert [sync] = first.syncs
    assert length(sync.rows) == 8
    window = apply_frame(nil, first)

    # zed в сети: из «не в сети» в «в сети» — удаление, вставка и заголовки.
    :ok = Kitsulan.Presence.set(people.zed, fake_session(), :online)
    {owner, second} = update(owner)
    assert second.base == first.version
    assert second.version > first.version
    assert second.syncs == []
    assert length(second.ops) <= 4
    window = apply_frame(window, second)

    # Из участников в кадре — только zed; остальное — заголовки и номера.
    assert [%GW.MemberListMember{user: %{username: "zed"}}] =
             for(%{op: {_, %GW.MemberListRow{kind: {:member, m}}}} <- second.ops, do: m)

    # Та же подписка ещё раз — окно целиком, и оно совпадает с собранным.
    owner = subscribe(owner, ctx, ctx.public, [{0, 99}], true)
    {owner, full} = full_update(owner)
    assert apply_frame(nil, full).entries == window.entries

    assert window.entries[2] == {:group, :online, 1}
    assert {"zed", :PRESENCE_STATUS_ONLINE, _} = window.entries[3]

    # Без `row_ops` — по-прежнему диапазоны целиком.
    {fox, _, _} = sync(port, ctx.user)
    fox = subscribe(fox, ctx, ctx.public, [{0, 99}])
    {_fox, old} = update(fox)
    assert {old.version, old.base, old.ops, old.ranges} == {0, nil, [], []}
    Client.close(owner)
  end

  test "построчно: новые диапазоны при листании — целиком, прежние — изменениями",
       %{conn: conn, port: port} = ctx do
    crowd(conn, ctx)
    {owner, _, _} = sync(port, ctx.owner)
    owner = subscribe(owner, ctx, ctx.public, [{0, 1}], true)
    {owner, first} = update(owner)

    owner = subscribe(owner, ctx, ctx.public, [{0, 1}, {2, 4}], true)
    {_owner, second} = update(owner)
    assert second.base == first.version
    assert second.ops == []
    assert [%{range: %{start: 2, end: 4}, rows: rows}] = second.syncs
    assert length(rows) == 3
    assert second.ranges == [%GW.RowRange{start: 0, end: 1}, %GW.RowRange{start: 2, end: 4}]
    window = apply_frame(apply_frame(nil, first), second)
    assert map_size(window.entries) == 5
  end

  test "построчно: окно после любых изменений — как окно целиком",
       %{conn: conn, port: port} = ctx do
    people = crowd(conn, ctx)
    {owner, _, _} = sync(port, ctx.owner)
    # Три диапазона: строки переезжают через их границы.
    ranges = [{0, 2}, {3, 5}, {6, 9}]
    owner = subscribe(owner, ctx, ctx.public, ranges, true)
    {owner, first} = update(owner)

    sessions = Map.new([:ann, :bob, :dan, :zed], &{&1, fake_session()})
    :rand.seed(:exsss, {372, 372, 372})

    # Шаг — от одного до трёх изменений: они приходят одним кадром.
    steps =
      for _ <- 1..12 do
        for _ <- 1..:rand.uniform(3) do
          person = Enum.random([:ann, :bob, :dan, :zed])

          if :rand.uniform(3) == 1,
            do: {:nickname, person, Enum.random(["ёж", "барсук", "аист", "кот", ""])},
            else: {:status, person, Enum.random([:online, :idle, :do_not_disturb, :offline])}
        end
      end

    Enum.reduce(steps, {owner, apply_frame(nil, first)}, fn changes, {owner, window} ->
      for change <- changes do
        case change do
          {:status, person, status} ->
            :ok = Kitsulan.Presence.set(people[person], sessions[person], status)

          {:nickname, person, nickname} ->
            update_member(conn, ctx, people[person], nickname: nickname)
        end
      end

      case update(owner, 1_000) do
        {owner, :timeout} ->
          {owner, window}

        {owner, frame} ->
          window = apply_frame(window, frame)
          owner = subscribe(owner, ctx, ctx.public, ranges, true)
          {owner, full} = full_update(owner)
          assert apply_frame(nil, full).entries == window.entries, inspect(changes)
          {owner, apply_frame(nil, full)}
      end
    end)
  end

  # --- SearchMembers ---

  defp search(conn, ctx, fields, token \\ nil) do
    request = struct(%G.SearchMembersRequest{guild_id: ctx.guild_id}, fields)
    guild_call(conn, "SearchMembers", request, token || ctx.owner)
  end

  test "источник вступления переживает отзыв, отбор идёт до разбиения на страницы",
       %{conn: conn} = ctx do
    {:ok, %{join_info: [creator, fox]}} = search(conn, ctx, [])
    assert {creator.user_id, creator.source} == {ctx.owner_id, :MEMBER_JOIN_SOURCE_CREATOR}

    assert {fox.user_id, fox.source, fox.inviter_id} ==
             {ctx.user_id, :MEMBER_JOIN_SOURCE_INVITE, ctx.owner_id}

    assert fox.invite_code != ""

    {:ok, _} =
      guild_call(conn, "RevokeInvite", %G.RevokeInviteRequest{code: fox.invite_code}, ctx.owner)

    join(conn, ctx, "ann")
    {:ok, result} = search(conn, ctx, join_sources: [:MEMBER_JOIN_SOURCE_INVITE], limit: 1)
    assert {result.total, result.join_info} == {2, [fox]}
    {:ok, result} = search(conn, ctx, invite_codes: [fox.invite_code])
    assert {result.total, result.join_info} == {1, [fox]}

    {:ok, result} =
      search(conn, ctx,
        join_sources: [:MEMBER_JOIN_SOURCE_CREATOR],
        invite_codes: [fox.invite_code]
      )

    assert result.total == 0

    assert {:error, "invalid_argument", _, _} =
             search(conn, ctx, join_sources: [:MEMBER_JOIN_SOURCE_UNSPECIFIED])
  end

  test "модератор видит участников, но не источники и не число совпадений по ним",
       %{conn: conn} = ctx do
    create = %G.CreateRoleRequest{
      guild_id: ctx.guild_id,
      name: "Модератор",
      permissions: Kitsulan.Guilds.Permissions.mask([:moderate_members])
    }

    {:ok, %{role: role}} = guild_call(conn, "CreateRole", create, ctx.owner)
    update_member(conn, ctx, ctx.user_id, replace_roles: true, role_ids: [role.role_id])
    assert {:ok, %{join_info: [], total: 2}} = search(conn, ctx, [], ctx.user)

    for filters <- [[join_sources: [:MEMBER_JOIN_SOURCE_CREATOR]], [invite_codes: ["secret"]]] do
      assert {:error, "permission_denied", _, _} = search(conn, ctx, filters, ctx.user)
    end
  end

  defp names(%{members: members, users: users}) do
    by_id = Map.new(users, &{&1.user_id, &1.username})
    Enum.map(members, &by_id[&1.user_id])
  end

  test "поиск участников: имя или id, роли (все), порядок, страницы, время вступления и учётной записи",
       %{conn: conn} = ctx do
    people = crowd(conn, ctx)

    {:ok, all} = search(conn, ctx, [])
    assert all.total == 6
    assert names(all) == ~w(owner fox ann bob dan zed)

    {:ok, page} =
      search(conn, ctx, sort: :MEMBER_SORT_USERNAME, descending: true, offset: 1, limit: 2)

    assert {page.total, names(page)} == {6, ~w(owner fox)}

    # По началу ника, отображаемого имени, имени пользователя; по id.
    {:ok, found} = search(conn, ctx, query: "АИ")
    assert names(found) == ["bob"]
    {:ok, found} = search(conn, ctx, query: "я")
    assert names(found) == ["ann"]
    {:ok, found} = search(conn, ctx, query: Integer.to_string(people.dan))
    assert names(found) == ["dan"]

    # Роли — все сразу; @everyone не сужает.
    {:ok, guards} = search(conn, ctx, role_ids: [people.guard, ctx.guild_id])
    assert {guards.total, names(guards)} == {2, ~w(fox ann)}
    {:ok, none} = search(conn, ctx, role_ids: [people.guard, people.council])
    assert none.total == 0

    # Время: вступившие после ann; учётные записи, созданные до fox.
    {:ok, %{members: members}} = search(conn, ctx, [])
    ann = Enum.find(members, &(&1.user_id == people.ann))
    {:ok, later} = search(conn, ctx, joined_since_ms: ann.joined_at_ms + 1)
    assert names(later) == ~w(bob dan zed)
    fox_ms = Kitsulan.Snowflake.parse(ctx.user_id).unix_ms
    {:ok, older} = search(conn, ctx, created_until_ms: fox_ms - 1)
    assert names(older) == ["owner"]

    # Без права управлять участниками — отказ.
    assert {:error, "permission_denied", _, _} = search(conn, ctx, [], ctx.user)
  end
end
