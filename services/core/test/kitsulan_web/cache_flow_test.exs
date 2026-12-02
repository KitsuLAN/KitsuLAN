defmodule KitsulanWeb.CacheFlowTest do
  @moduledoc """
  Р311: с включённым кешем записи видны сразу — отзыв сессии, отключение, профиль, настройки инстанса,
  политика размещения. Кеш один на узел, поэтому тест последовательный и включает его на время.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.{Admin, Cache, Identity, Instance, Messages}
  alias Kitsulan.Files.Placement
  alias Kitsulan.Message.V1, as: M

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup do
    previous = Application.get_env(:kitsulan, Kitsulan.Cache, [])
    Application.put_env(:kitsulan, Kitsulan.Cache, enabled: true)
    Cache.clear()

    on_exit(fn ->
      Application.put_env(:kitsulan, Kitsulan.Cache, previous)
      Cache.clear()
    end)
  end

  defp history(conn, token, channel) do
    call(
      conn,
      "kitsulan.message.v1.MessageService",
      "GetHistory",
      %M.GetHistoryRequest{
        channel_id: channel
      },
      token: token
    )
  end

  test "a closed session and a deactivated user are rejected at once", %{conn: conn} = ctx do
    # Сессия и маршрут — в кеше после первого вызова.
    assert {:ok, _} = history(conn, ctx.user, ctx.public)
    assert {:ok, _} = history(conn, ctx.user, ctx.public)

    Identity.close_sessions(ctx.user_id)
    assert {:error, "unauthenticated", _, _} = history(conn, ctx.user, ctx.public)
  end

  test "deactivation drops every session of the user", ctx do
    assert {:ok, _} = Identity.authenticate(ctx.user)
    {:ok, _} = Admin.deactivate(:cli, ctx.user_id, "проверка")
    assert Identity.authenticate(ctx.user) == :error
  end

  test "a profile change reaches the cached session", ctx do
    {:ok, %{user: user}} = Identity.authenticate(ctx.user)
    {:ok, _} = Identity.update_profile(user, %{username: nil, display_name: "Новое имя"})
    assert {:ok, %{user: %{display_name: "Новое имя"}}} = Identity.authenticate(ctx.user)
  end

  test "a person's card for history and events is cached; a profile change drops it", ctx do
    {:ok, %{user: user}} = Identity.authenticate(ctx.user)
    assert [%{display_name: name}] = Messages.Store.users([ctx.user_id])
    assert name == user.display_name

    {:ok, _} = Kitsulan.Profiles.update(user, %{username: nil, display_name: "Лиса из кеша"})
    assert [%{display_name: "Лиса из кеша"}] = Messages.Store.users([ctx.user_id])
  end

  test "instance settings and the placement policy are fresh after a save", ctx do
    assert Instance.settings().audit_log_days != 30
    {:ok, 30} = Admin.set_setting(:cli, "audit_log_days", "30")
    assert Instance.settings().audit_log_days == 30

    {:ok, _} = Instance.update_settings({:rpc, ctx.owner_id}, %{name: "Новая нора"})
    assert Instance.settings().name == "Новая нора"

    %{version: version, rules: rules} = Placement.get()
    {:ok, %{version: saved}} = Placement.save(:cli, rules, version)
    assert Placement.get().version == saved
  end

  test "a channel route and an unknown channel are both remembered", ctx do
    assert Messages.route(ctx.public) == {:ok, ctx.guild_id}
    assert {:error, %{code: :not_found}} = Messages.route(1)
    assert {:error, %{code: :not_found}} = Messages.route(1)
  end
end
