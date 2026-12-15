defmodule KitsulanWeb.Rpc.AccountDeletionTest do
  @moduledoc """
  Удаление учётной записи (Р92, Р287): отказы, срок и отмена входом, надгробие — имя свободно,
  вход и настройки стёрты, сообщения на месте, сообщества видят «удалённого».
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.Deletion
  alias Kitsulan.Identity.User
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Repo
  alias KitsulanWeb.GatewayClient, as: Client

  @identity "kitsulan.identity.v1.IdentityService"
  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp delete_account(conn, token, password),
    do:
      call(
        conn,
        @identity,
        "DeleteAccount",
        %Id.DeleteAccountRequest{confirmation: {:password, password}},
        token: token
      )

  defp login(conn, username, password) do
    request = %Id.LoginRequest{username: username, password: password, device_name: "тест"}
    call(conn, @identity, "Login", request)
  end

  test "владелец сообщества и последний администратор — отказ; неверный пароль — отказ",
       %{conn: conn} = ctx do
    assert {:error, "failed_precondition", %{code: :ERROR_CODE_FAILED_PRECONDITION}, error} =
             delete_account(conn, ctx.owner, "пароль-владельца")

    assert error_detail(error, Id.AccountDeletionBlocked).owned_guild_ids == [ctx.guild_id]

    assert {:error, "permission_denied", %{field_violations: [%{field: "password"}]}, _} =
             delete_account(conn, ctx.user, "не тот")

    # Лиса — единственный администратор: удалить нельзя.
    {:ok, _} = Kitsulan.Admin.set_admin(:cli, ctx.user_id, true)
    {:ok, _} = Kitsulan.Admin.set_admin(:cli, ctx.owner_id, false)

    assert {:error, "failed_precondition", %{code: :ERROR_CODE_FAILED_PRECONDITION}, error} =
             delete_account(conn, ctx.user, "пароль-лисы")

    assert error_detail(error, Id.AccountDeletionBlocked).last_admin
  end

  test "срок: сессии гаснут, вход до срока отменяет удаление", %{conn: conn} = ctx do
    {:ok, %{deletion_at_ms: at}} = delete_account(conn, ctx.user, "пароль-лисы")
    days = (at - System.system_time(:millisecond)) / 86_400_000
    assert days > 13.9 and days <= 14

    # Сессия погасла.
    assert {:error, "unauthenticated", _, _} = delete_account(conn, ctx.user, "пароль-лисы")

    # Владение удаляющему не передать.
    transfer = %G.TransferOwnershipRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      password: "пароль-владельца"
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "TransferOwnership", transfer, token: ctx.owner)

    # Вход отменяет удаление.
    {:ok, %{session: _}} = login(conn, "fox", "пароль-лисы")
    assert Repo.get(User, ctx.user_id).deletion_at == nil
    assert Deletion.finalize(ctx.user_id) == :cancelled
  end

  # Р287: выход из сообществ идёт после транзакции надгробия; сбой между ними — уборка доводит выход.
  test "надгробие, не вышедшее из сообществ, — уборка выводит его, повтор ничего не делает",
       ctx do
    member? = fn ->
      Repo.exists?(
        from m in "members", where: m.guild_id == ^ctx.guild_id and m.user_id == ^ctx.user_id
      )
    end

    # Состояние после сбоя: надгробие записано, выхода не было.
    Repo.update_all(from(u in User, where: u.id == ^ctx.user_id),
      set: [username: "deleted-#{ctx.user_id}", flags: 8, deleted_at: DateTime.utc_now()]
    )

    assert member?.()
    assert %{accounts_left: 1} = Kitsulan.Janitor.sweep()
    refute member?.()
    assert Deletion.leave_leftovers() == 0
  end

  test "надгробие: имя свободно, вход и настройки стёрты, сообщения на месте",
       %{conn: conn, port: port} = ctx do
    {:ok, _} =
      call(
        conn,
        @identity,
        "UpdateProfile",
        %Id.UpdateProfileRequest{
          bio: "профиль",
          pronouns: "она",
          timezone: "UTC",
          accent_color: 100
        },
        token: ctx.user
      )

    {:ok, _} =
      Kitsulan.Instance.update_settings({:panel, ctx.owner_id}, %{allow_user_applications: true})

    {:ok, app} = Kitsulan.DeveloperApplications.create(ctx.user_id, "CI")

    {:ok, token} =
      Kitsulan.Bots.manage(ctx.user_id, %Id.ManageApplicationBotRequest{
        action: :BOT_ACTION_CREATE,
        application_id: app.id
      })

    {:ok, bot_id} = Kitsulan.Bots.authenticate(token)

    {:ok, :ok} =
      Kitsulan.Bots.guild(ctx.owner_id, :install, %Id.InstallGuildBotRequest{
        guild_id: ctx.guild_id,
        application_id: app.id,
        bot_id: bot_id
      })

    {:ok, theme} = Kitsulan.SharedThemes.publish(ctx.user_id, ":root { color: red }")
    :ok = Kitsulan.Identity.UserNotes.set(ctx.user_id, ctx.owner_id, "заметка")
    _ = say(conn, ctx.user, ctx.public, "прощайте")
    {owner, _, _} = sync(port, ctx.owner)
    {:ok, _} = delete_account(conn, ctx.user, "пароль-лисы")

    Repo.update_all(from(u in User, where: u.id == ^ctx.user_id),
      set: [deletion_at: DateTime.add(DateTime.utc_now(), -1, :second)]
    )

    assert Deletion.finalize_due() == 1
    assert Kitsulan.DeveloperApplications.metadata(ctx.user_id) == []
    assert :error = Kitsulan.Bots.authenticate(token)
    assert Repo.get!(User, bot_id).deleted_at
    refute Repo.exists?(from b in "guild_bots", where: b.application_id == ^app.id)
    assert Kitsulan.SharedThemes.fetch(theme.code, "GET") == nil
    assert Kitsulan.Identity.UserNotes.list(ctx.user_id) == []

    dead = Repo.get(User, ctx.user_id)
    assert {dead.username, dead.display_name, dead.flags} == {"deleted-#{ctx.user_id}", "", 8}
    assert dead.deleted_at != nil

    assert {dead.bio, dead.pronouns, dead.accent_color, dead.timezone,
            dead.timezone_privacy_flags} == {"", "", nil, nil, 0}

    for table <- ~w(credentials devices user_settings read_states),
        do:
          assert(Repo.aggregate(from(r in table, where: r.user_id == ^ctx.user_id), :count) == 0)

    # Сообщение на месте, автор — тот же id.
    assert Repo.exists?(
             from m in "messages", where: m.author_id == ^ctx.user_id and m.content == "прощайте"
           )

    # Сообщество увидело надгробие, затем уход.
    {owner, %GW.ServerFrame{kind: {:event, %{kind: {:user_updated, %{user: seen}}}}}} =
      Client.recv_until(
        owner,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:user_updated, _}}}}, &1),
        2_000
      )

    assert {seen.username, seen.flags} == {"deleted-#{ctx.user_id}", 8}

    {_owner, %GW.ServerFrame{kind: {:event, %{kind: {:member_removed, removed}}}}} =
      Client.recv_until(
        owner,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:member_removed, _}}}}, &1),
        2_000
      )

    assert removed.user_id == ctx.user_id

    # Войти нельзя, имя свободно.
    assert {:error, "unauthenticated", _, _} = login(conn, "fox", "пароль-лисы")
    refute Repo.exists?(from u in User, where: u.username == "fox")
  end
end
