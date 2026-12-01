defmodule KitsulanWeb.Admin.SettingsTest do
  @moduledoc """
  Р298, часть 3: «Настройки» панели администратора — сервер, администрирование, приглашения на
  инстанс (создать с кодом один раз, отозвать — больше не тратится). Каждое изменение — в журнал
  инстанса с пометкой «панель».
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Phoenix.LiveViewTest

  alias Kitsulan.{Admin, Instance, Repo}
  alias Kitsulan.Identity.V1, as: Id

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Сессия панели — токеном владельца в её cookie: вход формой проверяет `PanelTest`, а предел
  # частоты входа считает попытки и по имени.
  setup %{conn: conn, owner: token} do
    %{conn: Plug.Test.init_test_session(conn, %{"admin_token" => token}), rpc: conn}
  end

  defp panel_audit(kind) do
    Repo.all(
      from a in "audit_log",
        where: a.kind == ^kind and a.source == 4,
        order_by: a.id,
        select: a.changes
    )
  end

  defp register(conn, username, code) do
    request = %Id.RegisterRequest{
      username: username,
      password: "пароль-#{username}",
      instance_invite: code
    }

    call(conn, "kitsulan.identity.v1.IdentityService", "Register", request)
  end

  test "сервер: имя, регистрация, срок журнала — в журнал «панель»; неверное — ошибка", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/admin/settings")

    html =
      view
      |> form("#instance-form", %{
        "name" => " Нора-2 ",
        "registration" => "closed",
        "change_log_days" => "45"
      })
      |> render_submit()

    assert html =~ "Сохранено."
    settings = Instance.settings()

    assert {settings.name, settings.registration_mode, settings.change_log_days} ==
             {"Нора-2", :closed, 45}

    assert [%{"name" => [_old, "Нора-2"], "registration_mode" => _, "change_log_days" => [_, 45]}] =
             panel_audit("instance.settings")

    html =
      view
      |> form("#instance-form", %{
        "name" => "Нора-2",
        "registration" => "closed",
        "change_log_days" => "0"
      })
      |> render_submit()

    assert html =~ "срок журнала"
    assert Instance.settings().change_log_days == 45
  end

  test "администрирование: сроки и флажки — по одной записи на изменённое", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/admin/settings")

    # У владельца нет кода из приложения — предупреждение рядом с обязательным кодом.
    assert html =~ "потеряете доступ к панели"

    view
    |> form("#admin-form", %{
      "device_ttl_days" => "90",
      "audit_log_days" => "30",
      "admin_recovery" => "false",
      "admin_totp_required" => "false"
    })
    |> render_submit()

    assert %{"device_ttl_days" => 90, "audit_log_days" => 30, "admin_recovery" => false} =
             Admin.settings()

    assert length(panel_audit("instance.settings")) == 3

    assert view |> form("#admin-form", %{"device_ttl_days" => "-1"}) |> render_submit() =~
             "число дней"
  end

  test "приглашение: код один раз, по нему регистрируются; отозванное не тратится",
       %{conn: conn, rpc: rpc} do
    {:ok, view, _html} = live(conn, ~p"/admin/settings")

    html =
      view |> form("#invite-form", %{"expires" => "day", "max_uses" => "2"}) |> render_submit()

    assert html =~ "Приглашение создано"
    [_, code] = Regex.run(~r/select-all font-mono">([^<]+)</, html)
    assert html =~ "/register?registration_url=" <> code
    assert {:ok, _} = register(rpc, "kit", code)

    assert [_] = panel_audit("instance.invite_create")
    {:ok, reopened, _html} = live(conn, ~p"/admin/settings")
    assert reopened |> element("#invite-list") |> render() =~ "1 / 2"

    html =
      view |> form("#invite-form", %{"expires" => "never", "max_uses" => "0"}) |> render_submit()

    [_, second] = Regex.run(~r/select-all font-mono">([^<]+)</, html)
    [%{invite: %{id: second_id}} | _] = Instance.list_invites()

    view |> element("#invite-#{second_id} button", "Отозвать") |> render_click()
    assert view |> element("#invite-#{second_id}") |> render() =~ "отозвано"

    assert [_] = panel_audit("instance.invite_revoke")

    assert {:error, _, _, _} = register(rpc, "kot", second)
  end
end
