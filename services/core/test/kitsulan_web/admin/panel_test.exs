defmodule KitsulanWeb.Admin.PanelTest do
  @moduledoc """
  Р298, часть 1: панель администратора — вход (только администратору, устройство «Панель
  администратора»), «Обзор» с живым состоянием сервера, выход и отзыв сессии.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Phoenix.LiveViewTest

  alias Kitsulan.Health
  alias Kitsulan.Identity.Device
  alias Kitsulan.Repo

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp login(conn, username, password),
    do: post(conn, ~p"/admin/login", %{"username" => username, "password" => password})

  defp panel_devices(user_id) do
    Repo.all(
      from d in Device,
        where: d.user_id == ^user_id and d.name == "Панель администратора",
        select: d.revoked_at
    )
  end

  test "без входа — на страницу входа; страница входа — по-русски", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/admin/login"}}} = live(conn, ~p"/admin")

    html = conn |> get(~p"/admin/login") |> html_response(200)
    assert html =~ "Вход в панель"
    assert html =~ ~s(name="username")
  end

  test "неверный пароль — 401; не администратор — отказ и его устройство тут же отозвано",
       %{conn: conn} = ctx do
    assert conn |> login("owner", "не тот") |> html_response(401) =~ "role=\"alert\""

    html = conn |> login("fox", "пароль-лисы") |> html_response(403)
    assert html =~ "только администратор"
    assert [revoked] = panel_devices(ctx.user_id)
    assert revoked != nil
  end

  test "перезагрузка без сборки приходит всем текущим сессиям один раз и записывается в журнал",
       ctx do
    {desk, _, _} = sync(ctx.port, ctx.user)
    {phone, _, _} = sync(ctx.port, ctx.user)
    {owner, _, _} = sync(ctx.port, ctx.owner)
    conn = login(ctx.conn, "owner", "пароль-владельца")
    {:ok, view, _} = live(conn, ~p"/admin")
    assert has_element?(view, "#clients", "Сборка не известна")
    button = element(view, "#clients [phx-click=clients_reload][data-confirm]")
    assert render_click(button) =~ "Команда перезагрузки отправлена"

    for client <- [desk, phone, owner] do
      assert {_, %{force_reload: true, build: "", urgent: false}} =
               next_ephemeral(client, :client_update)
    end

    assert [%{kind: "clients.reload", source: :panel} | _] = Kitsulan.Audit.instance_entries(1)
    {fresh, _, _} = sync(ctx.port, ctx.user)
    assert {_, :timeout} = next_ephemeral(fresh, :client_update, 250)
  end

  test "администратор входит: устройство панели, «Обзор» с проверками; выход отзывает",
       %{conn: conn} = ctx do
    conn = login(conn, "owner", "пароль-владельца")
    assert redirected_to(conn) == "/admin"
    assert [nil] = panel_devices(ctx.owner_id)
    %{status: "off"} = Health.check_now(:backup)

    {:ok, view, html} = live(conn, ~p"/admin")
    assert html =~ "Обзор"
    assert html =~ "Нора"
    assert has_element?(view, "#health-clock")
    assert has_element?(view, "#health-disk")
    assert has_element?(view, "#health-backup", "выключено")

    # Итог проверки приходит на открытую страницу сам.
    report = %{
      status: "low",
      free_bytes: 1_073_741_824,
      total_bytes: 21_474_836_480,
      checked_at: nil
    }

    Phoenix.PubSub.broadcast(Kitsulan.PubSub, Health.topic(), {:health, :disk, report})
    assert render(view) =~ "мало места"
    assert render(view) =~ "1.0 ГиБ из 20.0 (5%)"

    # Сборки клиента нет — честный отказ.
    assert view |> element("#clients") |> render() =~ "Сборка не известна"

    conn = post(conn, ~p"/admin/logout")
    assert redirected_to(conn) == "/admin/login"
    assert [revoked] = panel_devices(ctx.owner_id)
    assert revoked != nil
    assert {:error, {:redirect, %{to: "/admin/login"}}} = live(conn, ~p"/admin")
  end

  test "сессию панели закрыли с другого места — открытая страница уходит на вход",
       %{conn: conn} = ctx do
    conn = login(conn, "owner", "пароль-владельца")
    {:ok, view, _html} = live(conn, ~p"/admin")

    {:ok, _count} = Kitsulan.Admin.close_sessions(:cli, ctx.owner_id)
    assert_redirect(view, "/admin/login")
  end

  test "«Проверить сейчас» — проверка без ожидания срока", %{conn: conn} do
    conn = login(conn, "owner", "пароль-владельца")
    {:ok, view, _html} = live(conn, ~p"/admin")

    previous = Health.report(:disk)
    on_exit(fn -> Health.put(:disk, previous) end)
    view |> element("#health-disk button", "Проверить сейчас") |> render_click()
    assert eventually(fn -> render(view) =~ ~r/Свободно.*(в порядке|мало места)/s end)
  end

  test "беда на сервере — администратору в Synced и событием; другим — нет",
       %{port: port} = ctx do
    # На рабочей машине уже может быть предупреждение о свободном месте.
    previous = Health.report(:disk)
    on_exit(fn -> Health.put(:disk, previous) end)
    Health.check_now(:disk)
    baseline = Enum.map(Health.problems(), &Atom.to_string/1)
    refute "backup" in baseline
    {owner, synced, _} = sync(port, ctx.owner)
    assert synced.instance_health.problems == baseline
    {fox, fox_synced, _} = sync(port, ctx.user)
    assert fox_synced.instance_health == nil

    # Служба бэкапа записала неудачу — проверка видит беду.
    dir = Kitsulan.Health.Backup.dir()
    File.mkdir_p!(dir)

    File.write!(
      Path.join(dir, "backup"),
      "status=failed\nat=2026-12-01T03:00:00Z\nstep=pg_dump\n"
    )

    on_exit(fn ->
      File.rm_rf!(dir)
      Health.check_now(:backup)
    end)

    assert %{status: "failed"} = Health.check_now(:backup)
    {owner, %{health: %{problems: problems}}} = next_ephemeral(owner, :instance_health_updated)
    assert Enum.sort(problems) == Enum.sort(["backup" | baseline])
    assert {_fox, :timeout} = next_ephemeral(fox, :instance_health_updated, 300)

    # Та же беда при следующей проверке — без нового события.
    Health.check_now(:backup)
    assert {owner, :timeout} = next_ephemeral(owner, :instance_health_updated, 300)

    File.rm_rf!(dir)
    assert %{status: "off"} = Health.check_now(:backup)
    {_owner, %{health: %{problems: ^baseline}}} = next_ephemeral(owner, :instance_health_updated)
  end

  defp eventually(check, tries \\ 40) do
    cond do
      check.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && eventually(check, tries - 1)
    end
  end
end
