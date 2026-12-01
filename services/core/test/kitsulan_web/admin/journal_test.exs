defmodule KitsulanWeb.Admin.JournalTest do
  @moduledoc """
  Р298, часть 4: «Журнал» панели администратора — журнал инстанса страницами, кто и откуда
  (клиент, панель, CLI, сам сервер), «было → стало», причина, отбор по виду в адресе.
  """
  use KitsulanWeb.ConnCase, async: false

  import ExUnit.CaptureIO
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Phoenix.LiveViewTest

  alias Kitsulan.{Admin, Audit}

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Сессия панели — токеном владельца в её cookie: вход формой проверяет `PanelTest`, а предел
  # частоты входа считает попытки и по имени.
  setup %{conn: conn, owner: token} do
    %{conn: Plug.Test.init_test_session(conn, %{"admin_token" => token})}
  end

  defp rows(view), do: view |> element("#journal-entries") |> render() |> count("id=\"entry-")
  defp count(html, part), do: length(String.split(html, part)) - 1

  test "кто, откуда, было → стало и причина; отбор по виду — в адресе", %{conn: conn} = ctx do
    {:ok, _} = Admin.deactivate({:panel, ctx.owner_id}, ctx.user_id, "спам")
    {:ok, 30} = Admin.set_setting(:cli, "audit_log_days", "30")

    :ok =
      Audit.instance!(:server, %{kind: "user.delete", target_kind: "user", target_id: ctx.user_id})

    {:ok, view, html} = live(conn, ~p"/admin/journal")
    assert html =~ "Записи хранятся 30 дн."

    [deactivate, settings, server] = Audit.entries(:instance, limit: 3) |> Enum.reverse()
    deactivate_row = view |> element("#entry-#{deactivate.id}") |> render()
    assert deactivate_row =~ "Учётная запись отключена"
    assert deactivate_row =~ "@owner"
    assert deactivate_row =~ "из панели"
    assert deactivate_row =~ "@fox"
    assert deactivate_row =~ "deactivated:"
    assert deactivate_row =~ "нет → да"
    assert deactivate_row =~ "спам"

    settings_row = view |> element("#entry-#{settings.id}") |> render()
    assert settings_row =~ "Настройки изменены"
    assert settings_row =~ "Администратор на сервере"
    assert settings_row =~ "командой на сервере"
    assert settings_row =~ "audit_log_days:"
    assert settings_row =~ "90 → 30"

    server_row = view |> element("#entry-#{server.id}") |> render()
    assert server_row =~ "Сервер"
    assert server_row =~ "сам, по сроку"

    view |> form("#journal-filter", %{"kind" => "user.deactivate"}) |> render_change()
    assert_patch(view, "/admin/journal?kind=user.deactivate")
    table = view |> element("#journal-entries") |> render()
    assert table =~ "Учётная запись отключена"
    refute table =~ "Настройки изменены"

    view |> form("#journal-filter", %{"kind" => ""}) |> render_change()
    assert_patch(view, "/admin/journal")
    assert view |> element("#journal-entries") |> render() =~ "Настройки изменены"

    # Неизвестный вид в адресе — без отбора.
    {:ok, _view, html} = live(conn, ~p"/admin/journal?kind=nope")
    assert html =~ "Настройки изменены"
  end

  test "«Показать ещё» дочитывает старые записи", %{conn: conn} do
    for _ <- 1..55, do: :ok = Audit.instance!(:server, %{kind: "clients.update"})
    total = length(Audit.entries(:instance, limit: 1000))

    {:ok, view, _html} = live(conn, ~p"/admin/journal")
    assert rows(view) == 50
    view |> element("button", "Показать ещё") |> render_click()
    assert rows(view) == min(total, 100)
    refute has_element?(view, "button", "Показать ещё")
  end

  test "CLI показывает записи панели", ctx do
    {:ok, _} = Admin.close_sessions({:panel, ctx.owner_id}, ctx.user_id)
    output = capture_io(fn -> Kitsulan.AdminCLI.main(["audit", "1"]) end)
    assert output =~ "панель, человек #{ctx.owner_id}  user.sessions_close  user #{ctx.user_id}"
  end
end
