defmodule KitsulanWeb.Admin.PeopleTest do
  @moduledoc """
  Р298, часть 2: «Люди» панели администратора — поиск, карточка человека, отключить и включить,
  закрыть сессии; выдача администратора и сброс доступа — только подсказкой команды для сервера.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Phoenix.LiveViewTest

  alias Kitsulan.Identity.Device
  alias Kitsulan.Repo

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Сессия панели — токеном владельца в её cookie: вход формой проверяет `PanelTest`, а предел
  # частоты входа считает попытки и по имени.
  setup %{conn: conn, owner: token} do
    %{conn: Plug.Test.init_test_session(conn, %{"admin_token" => token}), rpc: conn}
  end

  defp active_devices(user_id),
    do:
      Repo.aggregate(
        from(d in Device, where: d.user_id == ^user_id and is_nil(d.revoked_at)),
        :count
      )

  test "список: пометки, поиск по началу имени", %{conn: conn} = ctx do
    {:ok, view, html} = live(conn, ~p"/admin/people")
    assert html =~ "@owner"
    assert html =~ "@fox"
    assert view |> element("#person-#{ctx.owner_id}") |> render() =~ "администратор"
    assert view |> element("#person-#{ctx.owner_id}") |> render() =~ "вы"

    view |> form("#people-search", %{"query" => "fo"}) |> render_change()
    table = view |> element("#people") |> render()
    assert table =~ "@fox"
    refute table =~ "@owner"

    assert view |> form("#people-search", %{"query" => "никого"}) |> render_change() =~
             "Никого не нашлось"
  end

  test "карточка: отключить с причиной — в журнал «панель», сессии оборваны; включить снова",
       %{conn: conn} = ctx do
    assert active_devices(ctx.user_id) > 0
    {:ok, view, html} = live(conn, ~p"/admin/people/#{ctx.user_id}")
    assert html =~ "Нора"
    assert html =~ "kitsulan-admin reset-access fox"
    assert html =~ "kitsulan-admin admin grant fox"

    html = view |> form("#deactivate-form", %{"reason" => "спам"}) |> render_submit()
    assert html =~ "Учётная запись отключена."
    assert html =~ "отключена с"
    assert active_devices(ctx.user_id) == 0

    assert [%{reason: "спам", source: 4, actor_id: actor}] =
             Repo.all(
               from a in "audit_log",
                 where: a.kind == "user.deactivate" and a.target_id == ^ctx.user_id,
                 select: %{reason: a.reason, source: a.source, actor_id: a.actor_id}
             )

    assert actor == ctx.owner_id

    html = view |> form("#reactivate-form", %{"reason" => ""}) |> render_submit()
    assert html =~ "Учётная запись включена."
    assert html =~ "действует"
  end

  test "закрыть сессии человека; свои — и панель уходит на вход", %{conn: conn} = ctx do
    {:ok, view, _html} = live(conn, ~p"/admin/people/#{ctx.user_id}")
    assert view |> element("#close-sessions") |> render_click() =~ "Сессии закрыты"
    assert active_devices(ctx.user_id) == 0

    {:ok, view, html} = live(conn, ~p"/admin/people/#{ctx.owner_id}")
    refute html =~ "deactivate-form"
    refute html =~ "admin revoke owner"
    view |> element("#close-sessions") |> render_click()
    assert_redirect(view, "/admin/login")
  end

  test "нет такого человека", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/admin/people/1")
    assert html =~ "Такого человека нет."
  end
end
