defmodule KitsulanWeb.Admin.LinksTest do
  @moduledoc """
  Р340: «Короткие ссылки» панели администратора — выключатель ссылок на чужие сайты, список с
  автором и поиском, удаление ссылки и всех ссылок человека с записью в журнал инстанса.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Phoenix.LiveViewTest

  alias Kitsulan.{Audit, Instance, ShortLinks}

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup %{conn: conn, owner: token} do
    on_exit(fn -> Instance.settings_changed() end)
    %{conn: Plug.Test.init_test_session(conn, %{"admin_token" => token})}
  end

  test "выключатель чужих сайтов — в журнал; список, поиск, удаление", %{conn: conn} = ctx do
    {:ok, view, html} = live(conn, ~p"/admin/links")
    assert html =~ "Короткие ссылки на чужие сайты"
    assert html =~ "Ни одной ссылки не нашлось."
    refute Instance.settings().external_short_links

    view |> form("#links-settings", %{"external_short_links" => "true"}) |> render_submit()
    assert Instance.settings().external_short_links
    [entry] = Audit.entries(:instance, kind: "instance.settings")
    assert entry.changes == %{"external_short_links" => [false, true]}

    {:ok, own, true} = ShortLinks.create(ctx.user_id, {:path, "/channels/1/2/3"})
    {:ok, evil, true} = ShortLinks.create(ctx.user_id, {:url, "https://evil.example/login"})
    {:ok, mine, true} = ShortLinks.create(ctx.owner_id, {:path, "/channels/4"})

    {:ok, view, html} = live(conn, ~p"/admin/links")
    assert html =~ "Всего 3, из них на чужие сайты — 1."
    row = view |> element("#link-#{evil.code}") |> render()
    assert row =~ "чужой сайт"
    assert row =~ "evil.example"
    assert row =~ "https://evil.example/login"
    assert row =~ "@fox"

    view |> form("#links-search", %{"query" => "evil"}) |> render_change()
    assert has_element?(view, "#link-#{evil.code}")
    refute has_element?(view, "#link-#{own.code}")

    view |> form("#links-search", %{"query" => ""}) |> render_change()

    assert view |> element("#link-#{evil.code} button", "Удалить") |> render_click() =~
             "Ссылка удалена."

    refute has_element?(view, "#link-#{evil.code}")
    assert [%{kind: "short_link.delete"}] = Audit.entries(:instance, kind: "short_link.delete")

    assert view |> element("#link-#{own.code} button", "Все ссылки автора") |> render_click() =~
             "Удалено ссылок: 1."

    refute has_element?(view, "#link-#{own.code}")
    assert has_element?(view, "#link-#{mine.code}")

    {:ok, _view, journal} = live(conn, ~p"/admin/journal")
    assert journal =~ "Короткая ссылка удалена"
    assert journal =~ "Короткие ссылки человека удалены"
  end
end
