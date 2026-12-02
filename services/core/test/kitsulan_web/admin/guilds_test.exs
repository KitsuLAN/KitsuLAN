defmodule KitsulanWeb.Admin.GuildsTest do
  @moduledoc """
  Р298, часть 4: «Сообщества» панели администратора — список с поиском по имени и id, карточка
  (владелец, каналы по категориям, участники, журнал сообщества), только просмотр.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Phoenix.LiveViewTest

  alias Kitsulan.{Audit, Guilds, Repo}
  alias Kitsulan.Guilds.Guild

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Сессия панели — токеном владельца в её cookie: вход формой проверяет `PanelTest`, а предел
  # частоты входа считает попытки и по имени.
  setup %{conn: conn, owner: token} do
    %{conn: Plug.Test.init_test_session(conn, %{"admin_token" => token})}
  end

  defp new_guild(owner_id, name) do
    {:ok, guild} =
      Guilds.create_guild(owner_id, %{name: name, initial_channels: [], icon_blake3: nil})

    guild
  end

  test "список: владелец, участники, каналы; поиск по началу имени и по id",
       %{conn: conn} = ctx do
    other = new_guild(ctx.user_id, "Барсучья")

    {:ok, view, _html} = live(conn, ~p"/admin/guilds")
    row = view |> element("#guild-#{ctx.guild_id}") |> render()
    assert row =~ "Нора"
    assert row =~ "@owner"
    assert row =~ ~r/>\s*2\s*</
    assert view |> element("#guild-#{other.id}") |> render() =~ "@fox"

    view |> form("#guilds-search", %{"query" => "бар"}) |> render_change()
    assert has_element?(view, "#guild-#{other.id}")
    refute has_element?(view, "#guild-#{ctx.guild_id}")

    view |> form("#guilds-search", %{"query" => to_string(ctx.guild_id)}) |> render_change()
    assert has_element?(view, "#guild-#{ctx.guild_id}")
    refute has_element?(view, "#guild-#{other.id}")

    assert view |> form("#guilds-search", %{"query" => "никакое"}) |> render_change() =~
             "Ни одного сообщества не нашлось."
  end

  test "карточка: каналы, участники с владельцем, журнал сообщества — не в журнале инстанса",
       %{conn: conn} = ctx do
    :ok =
      Audit.guild!(ctx.guild_id, :server, %{
        kind: "guild.ownership_inherited",
        target_kind: "user",
        target_id: ctx.user_id,
        reason: "owner_inactive",
        changes: %{"owner_id" => [ctx.owner_id, ctx.user_id]}
      })

    {:ok, view, html} = live(conn, ~p"/admin/guilds/#{ctx.guild_id}")
    assert html =~ "Нора"
    assert view |> element("#channel-#{ctx.public}") |> render() =~ "общий"
    assert view |> element("#channel-#{ctx.secret}") |> render() =~ "текстовый"
    assert view |> element("#member-#{ctx.owner_id}") |> render() =~ "владелец"
    assert has_element?(view, "#member-#{ctx.user_id}")

    journal = view |> element("#guild-journal") |> render()
    assert journal =~ "Владение наследнику"
    assert journal =~ "@fox"
    # Повод — кодом в базе, по-русски в панели (Р328).
    assert journal =~ "владелец долго не заходил"

    {:ok, _view, html} = live(conn, ~p"/admin/journal")
    refute html =~ "Владение наследнику"

    # Из карточки человека — в его сообщества.
    {:ok, _view, html} = live(conn, ~p"/admin/people/#{ctx.user_id}")
    assert html =~ "/admin/guilds/#{ctx.guild_id}"
  end

  test "удалённое сообщество — с пометкой", %{conn: conn} = ctx do
    Repo.update_all(from(g in Guild, where: g.id == ^ctx.guild_id),
      set: [deleted_at: DateTime.utc_now()]
    )

    {:ok, view, _html} = live(conn, ~p"/admin/guilds")
    assert view |> element("#guild-#{ctx.guild_id}") |> render() =~ "удалено"

    {:ok, _view, html} = live(conn, ~p"/admin/guilds/#{ctx.guild_id}")
    assert html =~ "уборка сотрёт его данные"
  end

  test "нет такого сообщества", %{conn: conn} do
    {:ok, _view, html} = live(conn, ~p"/admin/guilds/1")
    assert html =~ "Такого сообщества нет."
    {:ok, _view, html} = live(conn, ~p"/admin/guilds/abc")
    assert html =~ "Такого сообщества нет."
  end
end
