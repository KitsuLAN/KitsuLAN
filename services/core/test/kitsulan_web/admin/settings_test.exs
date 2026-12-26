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

  test "создание приложений открывается и закрывается через панель", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/settings")
    refute Instance.settings().allow_user_applications

    for value <- [true, false] do
      view
      |> form("#instance-form", %{"allow_user_applications" => to_string(value)})
      |> render_submit()

      assert Instance.settings().allow_user_applications == value
    end

    assert [
             %{"allow_user_applications" => [false, true]},
             %{"allow_user_applications" => [true, false]}
           ] = panel_audit("instance.settings")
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
        "max_bookmarks" => "125",
        "change_log_days" => "45"
      })
      |> render_submit()

    assert html =~ "Сохранено."
    settings = Instance.settings()

    assert settings.max_bookmarks == 125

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

  test "администратор меняет паузу каталога без перезапуска", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/settings")

    for value <- [true, false] do
      view
      |> form("#admin-form", %{"directory_applications_paused" => to_string(value)})
      |> render_submit()

      assert Kitsulan.Guilds.Directory.applications_paused?() == value
    end
  end

  test "профиль альфы задаёт только начальные значения" do
    alpha = Instance.initial_settings("alpha")
    assert alpha.max_attachment_bytes == 256 * 1024 * 1024
    assert alpha.large_attachment_bytes == 16 * 1024 * 1024
    assert alpha.large_quota_user_bytes == 2 * 1024 * 1024 * 1024
    assert alpha.large_quota_guild_bytes == 16 * 1024 * 1024 * 1024
    assert alpha.max_screen_share_bitrate == 4_000_000
    assert alpha.max_screen_share_fps == 30
    assert alpha.max_broadcasts == 1
    assert alpha.max_broadcast_viewers == 10
    assert {:error, _} = Admin.set_setting(:cli, "max_broadcasts", "-1")
    assert {:ok, 3} = Admin.set_setting(:cli, "max_broadcasts", "3")
    old = Application.fetch_env!(:kitsulan, :resource_profile)
    on_exit(fn -> Application.put_env(:kitsulan, :resource_profile, old) end)
    Application.put_env(:kitsulan, :resource_profile, "alpha")
    Instance.settings_changed()
    assert Instance.settings().max_broadcasts == 3
  end

  test "голос и видео: потолки в кбит/с и Мбит/с — настройки в бит/с, пределы инстанса", %{
    conn: conn
  } do
    {:ok, view, html} = live(conn, ~p"/admin/settings")
    assert html =~ "Голос и видео"

    # По умолчанию (Р323): звук 128 кбит/с, без предела людей, экран 1080p/60/9 Мбит/с, камера 720p.
    assert %{
             max_voice_bitrate: 128_000,
             max_screen_share_height: 1080,
             max_screen_share_fps: 60,
             max_screen_share_bitrate: 9_000_000,
             max_camera_height: 720
           } = Instance.limits()

    view
    |> form("#voice-form", %{
      "max_voice_bitrate" => "256",
      "max_voice_participants" => "40",
      "max_broadcast_viewers" => "40",
      "max_broadcasts" => "40",
      "max_screen_share_height" => "1440",
      "max_screen_share_fps" => "60",
      "max_screen_share_bitrate" => "20",
      "max_camera_height" => "1080"
    })
    |> render_submit()

    assert %{
             "max_voice_bitrate" => 256_000,
             "max_voice_participants" => 40,
             "max_broadcast_viewers" => 40,
             "max_broadcasts" => 40,
             "max_screen_share_height" => 1440,
             "max_screen_share_bitrate" => 20_000_000,
             "max_camera_height" => 1080
           } = Admin.settings()

    # Каждая изменённая — своей записью; частота кадров не менялась.
    assert length(panel_audit("instance.settings")) == 7
    assert Kitsulan.Voice.max_bitrate() == 256_000 and Kitsulan.Voice.max_participants() == 40
    assert %{max_screen_share_height: 1440, max_camera_height: 1080} = Instance.limits()

    assert view |> form("#voice-form", %{"max_screen_share_bitrate" => "80"}) |> render_submit() =~
             "число от 1000000 до 50000000"

    assert {:error, %{message: message}} =
             Admin.set_setting({:cli, nil}, "max_screen_share_fps", "45")

    assert message =~ "одно из: 15, 30, 60, 120"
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
