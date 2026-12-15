defmodule KitsulanWeb.Admin.BadgesTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Phoenix.LiveViewTest
  alias Kitsulan.InstanceBadges, as: Badges
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  @guild "kitsulan.guild.v1.GuildService"
  @identity "kitsulan.identity.v1.IdentityService"
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
       )
  @webp Base.decode64!("UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA")
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup ctx do
    %{
      panel: Plug.Test.init_test_session(ctx.conn, %{"admin_token" => ctx.owner}),
      actor: {:panel, ctx.owner_id}
    }
  end

  defp about(ctx, token) do
    {:ok, resp} =
      call(ctx.conn, @identity, "GetUserProfile", %Id.GetUserProfileRequest{user_id: ctx.user_id},
        token: token
      )

    resp.about
  end

  defp hide(ctx, ids) do
    call(
      ctx.conn,
      @identity,
      "UpdateProfile",
      %Id.UpdateProfileRequest{hidden_instance_badges: %Id.HiddenInstanceBadges{ids: ids}},
      token: ctx.user
    )
  end

  test "панель: загрузка, выдача, правило и отзыв", ctx do
    {:ok, view, _} = live(ctx.panel, ~p"/admin/badges")

    icon =
      file_input(view, "#badge-form-new", :icon, [
        %{name: "star.png", content: @png, type: "image/png"}
      ])

    render_upload(icon, "star.png")

    view
    |> form("#badge-form-new", %{"name" => "Звезда", "description" => "С нами с начала"})
    |> render_submit()

    [b] = Badges.list()
    assert b.name == "Звезда"
    assert get(ctx.conn, ~p"/instance-badges/#{b.image_key}") |> response(200) == @png
    {:ok, person, _} = live(ctx.panel, ~p"/admin/people/#{ctx.user_id}")
    person |> element("#person-badge-#{b.id} [phx-click=grant]") |> render_click()

    assert [%{name: "Звезда", description: "С нами с начала"}] =
             about(ctx, ctx.owner).instance_badges

    {:ok, view, _} = live(ctx.panel, ~p"/admin/badges")
    view |> form("#rule-#{b.id}", %{"role" => to_string(ctx.guild_id)}) |> render_submit()
    person |> element("#person-badge-#{b.id} [phx-click=revoke]") |> render_click()
    assert length(about(ctx, ctx.owner).instance_badges) == 1
    view |> element("#badge-#{b.id} [phx-click=unbind]") |> render_click()
    assert about(ctx, ctx.owner).instance_badges == []
  end

  test "роль, ручная выдача, скрытие только владельцем и удаление", ctx do
    {:ok, id} = Badges.save(ctx.actor, nil, %{"name" => "Рейд"}, @png)

    {:ok, %{role: role}} =
      call(
        ctx.conn,
        @guild,
        "CreateRole",
        %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "Команда"},
        token: ctx.owner
      )

    {:ok, 1} = Badges.rule(ctx.actor, id, role.role_id, true)
    assert about(ctx, ctx.owner).instance_badges == []

    roles = fn ids ->
      assert {:ok, _} =
               call(
                 ctx.conn,
                 @guild,
                 "UpdateMember",
                 %G.UpdateMemberRequest{
                   guild_id: ctx.guild_id,
                   user_id: ctx.user_id,
                   replace_roles: true,
                   role_ids: ids
                 },
                 token: ctx.owner
               )
    end

    roles.([role.role_id])
    assert [%{id: ^id}] = about(ctx, ctx.owner).instance_badges
    {:ok, 1} = Badges.grant(ctx.actor, id, ctx.user_id, true)
    assert {:ok, 0} = Badges.grant(ctx.actor, id, ctx.user_id, true)
    assert {:ok, _} = hide(ctx, [id])
    assert %{instance_badges: [], hidden_instance_badge_ids: []} = about(ctx, ctx.owner)

    assert %{instance_badges: [%{id: ^id}], hidden_instance_badge_ids: [^id]} =
             about(ctx, ctx.user)

    assert {:ok, _} = hide(ctx, [])
    roles.([])
    assert [%{id: ^id}] = about(ctx, ctx.owner).instance_badges
    {:ok, 1} = Badges.grant(ctx.actor, id, ctx.user_id, false)
    assert about(ctx, ctx.user).instance_badges == []
    roles.([role.role_id])
    assert {:ok, ^id} = Badges.save(ctx.actor, id, %{"name" => "Легенда"}, nil)
    assert [%{name: "Легенда"}] = about(ctx, ctx.owner).instance_badges
    assert {:ok, _} = hide(ctx, [id])
    assert {:ok, _} = Badges.delete(ctx.actor, id)
    assert Badges.rules() == %{}
    assert about(ctx, ctx.user).instance_badges == []
  end

  test "каждый значок можно скрывать отдельно, правила не дублируют выдачу", ctx do
    {:ok, first} = Badges.save(ctx.actor, nil, %{"name" => "Первый"}, @png)
    {:ok, second} = Badges.save(ctx.actor, nil, %{"name" => "Второй"}, @webp)
    assert {:ok, _} = hide(ctx, [first])
    {:ok, 1} = Badges.rule(ctx.actor, first, ctx.guild_id, true)
    {:ok, 1} = Badges.grant(ctx.actor, first, ctx.user_id, true)
    {:ok, 1} = Badges.grant(ctx.actor, second, ctx.user_id, true)
    assert [%{id: ^first}, %{id: ^second}] = about(ctx, ctx.owner).instance_badges
    assert {:ok, _} = hide(ctx, [second])
    assert [%{id: ^first}] = about(ctx, ctx.owner).instance_badges
    assert {:ok, _} = hide(ctx, [first])
    assert [%{id: ^second}] = about(ctx, ctx.owner).instance_badges
    assert {:ok, _} = Badges.delete(ctx.actor, first)
    assert about(ctx, ctx.user).hidden_instance_badge_ids == []
    assert [%{id: ^second}] = about(ctx, ctx.user).instance_badges
  end

  test "проверка изображения, текста и доступа", ctx do
    assert {:error, _} =
             live(
               Plug.Test.init_test_session(ctx.conn, %{"admin_token" => ctx.user}),
               ~p"/admin/badges"
             )

    for bad <- [nil, "<svg/>", binary_part(@png, 0, 29), :binary.copy("a", 262_145)] do
      assert {:error, :image} = Badges.save(ctx.actor, nil, %{"name" => "Тест"}, bad)
    end

    assert {:error, :text} = Badges.save(ctx.actor, nil, %{"name" => " "}, @png)
    assert {:ok, _} = Badges.save(ctx.actor, nil, %{"name" => "WebP"}, @webp)
    assert {:error, "invalid_argument", _, _} = hide(ctx, [0])
  end
end
