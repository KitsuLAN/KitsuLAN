defmodule KitsulanWeb.ProfileTest do
  @moduledoc """
  Ш5.2в, часть 2: профиль (имя пользователя и отображаемое имя, Р11) и смена
  пароля. `UserUpdated`
  — всем, кто видит пользователя, по одному на сессию; смена пароля гасит
  сессии остальных устройств, сессия этого остаётся.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias KitsulanWeb.GatewayClient, as: Client

  @identity "kitsulan.identity.v1.IdentityService"
  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Другие модули входят с тем же именем. Песочница БД не сбрасывает счётчик ETS.
  setup do
    reset = fn ->
      :ets.match_delete(Kitsulan.RateLimit, {{{:login, :subject, "fox"}, :_}, :_, :_})
    end

    reset.()
    on_exit(reset)
    :ok
  end

  defp update_profile(conn, token, fields) do
    call(conn, @identity, "UpdateProfile", struct!(Id.UpdateProfileRequest, fields), token: token)
  end

  defp change_password(conn, token, current, new) do
    request = %Id.ChangePasswordRequest{
      confirmation: {:current_password, current},
      new_password: new
    }

    call(conn, @identity, "ChangePassword", request, token: token)
  end

  defp login(conn, username, password) do
    call(conn, @identity, "Login", %Id.LoginRequest{
      username: username,
      password: password,
      device_name: "Планшет"
    })
  end

  defp user_updated(client, timeout \\ 2_000) do
    case Client.recv_until(
           client,
           &match?(%GW.ServerFrame{kind: {:event, %{kind: {:user_updated, _}}}}, &1),
           timeout
         ) do
      {client, %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {:user_updated, e}}}}} ->
        assert seq > 0
        {client, e.user}

      {client, :timeout} ->
        {client, :timeout}
    end
  end

  test "предпочтение ответа передаётся с карточкой и участием, сброс отличается от пропуска",
       ctx do
    {observer, _, _} = sync(ctx.port, ctx.owner)
    local = %G.UpdateMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id}

    change = fn token, flags ->
      call(ctx.conn, @guilds, "UpdateMember", %{local | mention_flags: flags}, token: token)
    end

    assert {:ok, %{member: %{mention_flags: 0}}} = change.(ctx.user, nil)
    assert {:error, "permission_denied", _, _} = change.(ctx.owner, 1)

    assert {:ok, %{user: %{mention_flags: 5}}} =
             update_profile(ctx.conn, ctx.user, mention_flags: 5)

    {observer, %{mention_flags: 5}} = user_updated(observer)
    assert {:ok, %{member: %{mention_flags: 6}}} = change.(ctx.user, 6)

    {observer, %{kind: {:event, %{kind: {:member_updated, %{member: %{mention_flags: 6}}}}}}} =
      Client.recv_until(
        observer,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:member_updated, _}}}}, &1),
        2000
      )

    Client.close(observer)

    for value <- [3, 4, 7, 8, 256] do
      assert {:error, "invalid_argument", _, _} = change.(ctx.user, value)

      assert {:error, "invalid_argument", _, _} =
               update_profile(ctx.conn, ctx.user, mention_flags: value)
    end

    assert {:ok, %{user: %{mention_flags: 5}}} = update_profile(ctx.conn, ctx.user, bio: "Текст")
    assert {:ok, %{member: %{mention_flags: 6}}} = change.(ctx.user, nil)

    role = %G.UpdateRoleRequest{guild_id: ctx.guild_id, role_id: ctx.guild_id, permissions: 0}
    assert {:ok, _} = call(ctx.conn, @guilds, "UpdateRole", role, token: ctx.owner)

    for value <- [1, 2, 5, 6, 0] do
      assert {:ok, %{member: %{mention_flags: ^value}}} = change.(ctx.user, value)

      assert {:ok, %{user: %{mention_flags: ^value}}} =
               update_profile(ctx.conn, ctx.user, mention_flags: value)
    end
  end

  test "после повторного вступления сохраняется только выбор аккаунта", ctx do
    req = %G.UpdateMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id, mention_flags: 2}
    assert {:ok, _} = update_profile(ctx.conn, ctx.user, mention_flags: 1)
    assert {:ok, _} = call(ctx.conn, @guilds, "UpdateMember", req, token: ctx.user)

    leave = %G.LeaveGuildRequest{
      guild_id: ctx.guild_id,
      issued_at_ms: System.os_time(:millisecond)
    }

    assert {:ok, _} = call(ctx.conn, @guilds, "LeaveGuild", leave, token: ctx.user)

    {:ok, %{invite: invite}} =
      call(ctx.conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    assert {:ok, _} =
             call(ctx.conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
               token: ctx.user
             )

    assert {:ok, %{member: %{mention_flags: 0}}} =
             call(ctx.conn, @guilds, "UpdateMember", %{req | mention_flags: nil}, token: ctx.user)

    assert {:ok, %{account: %{user: %{mention_flags: 1}}}} =
             call(ctx.conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: ctx.user)
  end

  test "профиль: имя пользователя и отображаемое, проверки, событие — каждому, кто видит, по одному",
       %{conn: conn, port: port} = ctx do
    # Вторая общая гильдия: событие придёт сессии от обеих, клиенту — одно.
    {:ok, %{guild: second}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Вторая"}, token: ctx.owner)

    {:ok, %{invite: invite}} =
      call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: second.guild_id},
        token: ctx.owner
      )

    {:ok, _} =
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
        token: ctx.user
      )

    {owner, _, _} = sync(port, ctx.owner)
    {phone, _, _} = sync(port, ctx.user)

    {:ok, %{user: user}} =
      update_profile(conn, ctx.user, username: " Lisa.Fox ", display_name: "  Лиса  ")

    assert {user.user_id, user.username, user.display_name} == {ctx.user_id, "lisa.fox", "Лиса"}

    {owner, seen} = user_updated(owner)
    assert seen == user
    assert {_owner, :timeout} = user_updated(owner, 300)

    {phone, seen} = user_updated(phone)
    assert seen == user
    assert {phone, :timeout} = user_updated(phone, 300)

    # Только отображаемое имя; пустое — показывать имя пользователя.
    {:ok, %{user: user}} = update_profile(conn, ctx.user, display_name: "")
    assert {user.username, user.display_name} == {"lisa.fox", ""}
    {phone, %{display_name: ""}} = user_updated(phone)

    # Ничего не изменилось — события нет.
    {:ok, _} = update_profile(conn, ctx.user, username: "lisa.fox")
    assert {_phone, :timeout} = user_updated(phone, 300)

    assert {:error, "already_exists", %{field_violations: [%{field: "username"}]}, _} =
             update_profile(conn, ctx.user, username: "owner")

    assert {:error, "invalid_argument", %{field_violations: [%{field: "username"}]}, _} =
             update_profile(conn, ctx.user, username: "лиса")

    assert {:error, "invalid_argument", %{field_violations: [%{field: "display_name"}]}, _} =
             update_profile(conn, ctx.user, display_name: String.duplicate("я", 65))

    # Вход — по новому имени; старое свободно.
    assert {:ok, _} = login(conn, "lisa.fox", "пароль-лисы")
    assert {:error, "unauthenticated", _, _} = login(conn, "fox", "пароль-лисы")
  end

  test "смена пароля: проверка текущим, остальные устройства гаснут, это — остаётся",
       %{conn: conn, port: port} = ctx do
    {:ok, %{session: other}} = login(conn, "fox", "пароль-лисы")
    {other_client, _, _} = sync(port, other.token)

    # Время пароля — с регистрации; смена его двигает.
    {:ok, %{account: %{password_changed_at_ms: registered_at}}} =
      call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: ctx.user)

    assert registered_at > 0

    assert {:error, "permission_denied", %{field_violations: [%{field: "current_password"}]}, _} =
             change_password(conn, ctx.user, "не-тот-пароль", "новый-пароль-лисы")

    assert {:error, "invalid_argument", %{field_violations: [%{field: "new_password"}]}, _} =
             change_password(conn, ctx.user, "пароль-лисы", "коротко")

    assert {:ok, %{revoked_devices: 1}} =
             change_password(conn, ctx.user, "пароль-лисы", "новый-пароль-лисы")

    assert {_, {:closed, 4009}} = Client.recv(other_client)

    assert {:error, "unauthenticated", _, _} =
             call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: other.token)

    assert {:ok, %{account: %{user: %{username: "fox"}, password_changed_at_ms: changed_at}}} =
             call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: ctx.user)

    assert changed_at > registered_at

    assert {:error, "unauthenticated", _, _} = login(conn, "fox", "пароль-лисы")
    assert {:ok, _} = login(conn, "fox", "новый-пароль-лисы")
  end
end
