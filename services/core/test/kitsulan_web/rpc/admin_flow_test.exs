defmodule KitsulanWeb.Rpc.AdminFlowTest do
  @moduledoc "Ш9а: люди сервера, отключение (Р125), сброс доступа (Р12), журнал (Р149), устройства (Р152), CLI (Р154)."
  use KitsulanWeb.ConnCase, async: false

  import ExUnit.CaptureIO
  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.{Admin, AdminCLI, Audit, Identity, Repo}
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.V1, as: Inst

  @instance "kitsulan.instance.v1.InstanceService"
  @identity "kitsulan.identity.v1.IdentityService"

  setup [:put_client_ip, :gateway_world, :reset_limits]

  # Окно предела входа по имени (10 в минуту) — одно на весь прогон, а здесь «fox» входит часто:
  # после модуля — сбросить, чтобы следующие тесты не упёрлись в чужие попытки.
  defp reset_limits(_ctx) do
    on_exit(fn -> :ets.delete_all_objects(Kitsulan.RateLimit) end)
  end

  defp login(conn, password \\ "пароль-лисы"),
    do: call(conn, @identity, "Login", %Id.LoginRequest{username: "fox", password: password})

  defp account(conn, token),
    do: call(conn, @identity, "GetAccount", %Id.GetAccountRequest{}, token: token)

  test "люди сервера — только администратору", %{conn: conn} = ctx do
    {:ok, %{users: users}} =
      call(conn, @instance, "ListUsers", %Inst.ListUsersRequest{}, token: ctx.owner)

    assert [{"owner", true}, {"fox", false}] == Enum.map(users, &{&1.user.username, &1.admin})
    assert Enum.all?(users, &(&1.devices >= 1 and &1.created_at_ms > 0))

    {:ok, %{users: [fox]}} =
      call(conn, @instance, "ListUsers", %Inst.ListUsersRequest{query: "FO"}, token: ctx.owner)

    assert fox.user.user_id == ctx.user_id

    assert {:error, "permission_denied", _, _} =
             call(conn, @instance, "ListUsers", %Inst.ListUsersRequest{}, token: ctx.user)
  end

  test "отключить: сессии оборваны, вход закрыт, данные на месте; включить — снова входит",
       %{conn: conn} = ctx do
    deactivate = %Inst.DeactivateUserRequest{user_id: ctx.user_id, reason: "спам"}
    {:ok, %{user: user}} = call(conn, @instance, "DeactivateUser", deactivate, token: ctx.owner)
    assert user.deactivated_at_ms > 0 and user.devices == 0

    assert {:error, "unauthenticated", _, _} = account(conn, ctx.user)
    assert {:error, "permission_denied", _, _} = login(conn)

    # Неверный пароль — как у всех: что учётная запись отключена, по нему не узнать.
    assert {:error, "unauthenticated", _, _} = login(conn, "не-тот")

    # Себя — нельзя.
    self_request = %Inst.DeactivateUserRequest{user_id: ctx.owner_id}

    assert {:error, "invalid_argument", _, _} =
             call(conn, @instance, "DeactivateUser", self_request, token: ctx.owner)

    {:ok, %{user: user}} =
      call(conn, @instance, "ReactivateUser", %Inst.ReactivateUserRequest{user_id: ctx.user_id},
        token: ctx.owner
      )

    assert user.deactivated_at_ms == 0
    assert {:ok, %{session: %{token: token}}} = login(conn)
    assert {:ok, _} = account(conn, token)

    # Журнал инстанса: кто, что, причина, «было → стало».
    [reactivated, deactivated] = Audit.instance_entries(2)

    assert {deactivated.kind, deactivated.source, deactivated.actor_id, deactivated.reason} ==
             {"user.deactivate", :rpc, ctx.owner_id, "спам"}

    assert deactivated.changes == %{"deactivated" => [false, true]}
    assert reactivated.kind == "user.reactivate"
  end

  test "журнал: настройки, приглашение на сервер и правила размещения — кто и что изменил",
       %{conn: conn} = ctx do
    settings = %Inst.UpdateInstanceSettingsRequest{instance_name: "Нора-2", change_log_days: 45}
    {:ok, _} = call(conn, @instance, "UpdateInstanceSettings", settings, token: ctx.owner)
    # Ничего не изменилось — записи нет.
    {:ok, _} = call(conn, @instance, "UpdateInstanceSettings", settings, token: ctx.owner)

    invite = %Inst.CreateInstanceInviteRequest{max_uses: 3}
    {:ok, _} = call(conn, @instance, "CreateInstanceInvite", invite, token: ctx.owner)

    {:ok, %{rules: rules, version: version}} =
      call(conn, @instance, "GetPlacementRules", %Inst.GetPlacementRulesRequest{},
        token: ctx.owner
      )

    save = %Inst.SavePlacementRulesRequest{rules: rules, expected_version: version}
    {:ok, _} = call(conn, @instance, "SavePlacementRules", save, token: ctx.owner)

    assert [placement, invite_entry, settings_entry] = Audit.instance_entries(3)
    assert Enum.all?([placement, invite_entry, settings_entry], &(&1.actor_id == ctx.owner_id))
    assert settings_entry.kind == "instance.settings"
    assert %{"name" => ["Нора", "Нора-2"], "change_log_days" => [30, 45]} = settings_entry.changes

    assert {invite_entry.kind, invite_entry.changes["max_uses"]} ==
             {"instance.invite_create", [nil, 3]}

    assert placement.kind == "placement.rules_save"
    assert placement.changes["version"] == [version, version + 1]
  end

  test "сбросить доступ: код на сутки, один раз; выключено настройкой — отказ",
       %{conn: conn} = ctx do
    {:ok, code} = Admin.reset_access(:cli, ctx.user_id)
    assert {:error, "unauthenticated", _, _} = account(conn, ctx.user)

    recover = %Id.RecoverWithCodeRequest{
      username: "fox",
      recovery_code: code,
      new_password: "новый-пароль-лисы"
    }

    assert {:ok, _} = call(conn, @identity, "RecoverWithCode", recover)
    assert {:error, "unauthenticated", _, _} = call(conn, @identity, "RecoverWithCode", recover)
    assert {:ok, _} = login(conn, "новый-пароль-лисы")

    # Просроченный код не принимается.
    {:ok, stale} = Admin.reset_access(:cli, ctx.user_id)

    Repo.update_all(from(r in "recovery_codes", where: not is_nil(r.expires_at)),
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)]
    )

    assert {:error, "unauthenticated", _, _} =
             call(conn, @identity, "RecoverWithCode", %{recover | recovery_code: stale})

    {:ok, false} = Admin.set_setting(:cli, "admin_recovery", "off")
    assert {:error, %{code: :permission_denied}} = Admin.reset_access(:cli, ctx.user_id)

    assert [%{kind: "instance.settings", source: :cli} | _] = Audit.instance_entries(5)
  end

  test "устройства: без входа дольше срока и сверх предела — отозваны", %{conn: conn} = ctx do
    for _ <- 1..3, do: {:ok, _} = login(conn)

    assert Repo.aggregate(
             from(d in "devices", where: d.user_id == ^ctx.user_id and is_nil(d.revoked_at)),
             :count
           ) == 4

    # Сверх двух на человека — самые давние.
    assert Identity.expire_devices(0, 2) >= 2

    assert Repo.aggregate(
             from(d in "devices", where: d.user_id == ^ctx.user_id and is_nil(d.revoked_at)),
             :count
           ) == 2

    # Без входа дольше срока.
    Repo.update_all(from(d in "devices", where: d.user_id == ^ctx.user_id),
      set: [last_seen_at: DateTime.add(DateTime.utc_now(), -200 * 86_400, :second)]
    )

    assert Identity.expire_devices(180, 100) == 2
    assert {:error, "unauthenticated", _, _} = account(conn, ctx.user)
  end

  test "CLI: люди, настройки, журнал, последний администратор, неизвестная команда", ctx do
    cli = fn args ->
      capture_io(fn -> AdminCLI.main_encoded(Base.encode64(Enum.join(args, <<0>>))) end)
    end

    assert cli.(["users"]) =~ "owner"
    assert cli.(["users"]) =~ "всего: 2"
    assert cli.(["settings", "device_ttl_days", "30"]) =~ "device_ttl_days = 30"
    assert cli.(["settings"]) =~ "device_ttl_days = 30"
    assert cli.(["settings", "device_ttl_days", "-1"]) =~ "ошибка"
    assert cli.(["deactivate", "fox", "проверка", "причины"]) =~ "отключён"
    assert cli.(["audit"]) =~ "CLI  user.deactivate  user #{ctx.user_id}"
    assert cli.(["audit"]) =~ "проверка причины"
    assert cli.(["admin", "revoke", "owner"]) =~ "последний администратор"
    assert cli.(["reset-access", "никто"]) =~ "нет человека"
    assert cli.(["что-то"]) =~ "неизвестная команда"
    assert cli.([]) =~ "kitsulan-admin"
    # Имя с кавычками и #{…} — строка, а не код.
    assert cli.(["user", ~s(x"\#{1+1})]) =~ "нет человека"
    assert Jason.decode!(cli.(["support-bundle"]))["status"]["users"] == 2
  end
end
