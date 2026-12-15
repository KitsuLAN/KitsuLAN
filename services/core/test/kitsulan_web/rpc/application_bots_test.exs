defmodule KitsulanWeb.Rpc.ApplicationBotsTest do
  use KitsulanWeb.ConnCase, async: false
  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Identity.V1, as: I
  alias Kitsulan.{Bots, Repo, DeveloperApplications}
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup ctx do
    {:ok, _} = Kitsulan.Instance.update_settings(:cli, %{allow_user_applications: true})
    {:ok, app} = DeveloperApplications.create(ctx.user_id, "Builds")
    %{id: app.id}
  end

  defp rpc(c, token, method, data),
    do: call(c.conn, "kitsulan.identity.v1.IdentityService", method, data, token: token)

  defp manage(c, action, history \\ false),
    do:
      rpc(c, c.user, "ManageApplicationBot", %I.ManageApplicationBotRequest{
        application_id: c.id,
        action: action,
        request_send: true,
        request_history: history
      })

  defp list(c),
    do: rpc(c, c.owner, "ListGuildBots", %I.ListGuildBotsRequest{guild_id: c.guild_id})

  defp preview(c),
    do:
      rpc(c, c.owner, "PreviewGuildBot", %I.PreviewGuildBotRequest{
        guild_id: c.guild_id,
        application_id: c.id
      })

  test "токен только при выпуске, перевыпуск, отзыв и защита учётной записи", c do
    assert {:ok, %{token: first}} = manage(c, :BOT_ACTION_CREATE)
    assert {:ok, id} = Bots.authenticate(first)
    assert :error = Kitsulan.Identity.authenticate(first)
    assert :error = Bots.authenticate(c.user)
    assert :error = Bots.authenticate("klb_" <> String.duplicate("x", 43))
    refute Repo.exists?(from x in "credentials", where: x.user_id == ^id)
    assert {:error, _, _, _} = manage(c, :BOT_ACTION_CREATE)

    assert {:error, "not_found", _, _} =
             rpc(c, c.owner, "ManageApplicationBot", %I.ManageApplicationBotRequest{
               application_id: c.id,
               action: :BOT_ACTION_ROTATE
             })

    assert {:ok,
            %{applications: [%{has_token: true, bot: %{bot_id: ^id, name: "Builds"}}]} = response} =
             rpc(c, c.user, "ListDeveloperApplications", %I.ListDeveloperApplicationsRequest{})

    refute inspect(response) =~ first
    assert {:error, _} = Kitsulan.Admin.reset_access(:cli, id)
    assert {:error, _} = Kitsulan.Admin.set_admin(:cli, id, true)
    assert {:ok, %{token: second}} = manage(c, :BOT_ACTION_ROTATE)
    assert :error = Bots.authenticate(first)
    assert {:ok, ^id} = Bots.authenticate(second)
    assert {:ok, %{token: ""}} = manage(c, :BOT_ACTION_REVOKE)
    assert :error = Bots.authenticate(second)
    assert {:ok, %{token: third}} = manage(c, :BOT_ACTION_ROTATE)
    assert {:ok, _} = DeveloperApplications.delete(c.user_id, c.id)
    assert :error = Bots.authenticate(third)
    assert Repo.get!(Kitsulan.Identity.User, id).deleted_at
  end

  test "создатель не управляет сообществом, история требует запроса", c do
    {:ok, _} = manage(c, :BOT_ACTION_CREATE)
    {:ok, %{bot: b}} = preview(c)
    refute b.requests_history

    r = %I.InstallGuildBotRequest{
      guild_id: c.guild_id,
      application_id: c.id,
      bot_id: b.bot_id,
      send: true
    }

    assert {:error, "permission_denied", _, _} = rpc(c, c.user, "InstallGuildBot", r)

    assert {:error, "invalid_argument", _, _} =
             rpc(c, c.owner, "InstallGuildBot", %{r | history: true})

    assert {:ok, %{installations: []}} = list(c)
    assert {:ok, _} = rpc(c, c.owner, "InstallGuildBot", r)
    assert {:ok, %{installations: [%{history: false, send: true}]}} = list(c)
    assert {:ok, _} = DeveloperApplications.delete(c.user_id, c.id)
    assert {:ok, %{installations: []}} = list(c)
  end

  test "история только после подтверждения, изменение прав и удаление", c do
    {:ok, _} = manage(c, :BOT_ACTION_CREATE, true)
    {:ok, %{bot: b}} = preview(c)
    r = %I.InstallGuildBotRequest{guild_id: c.guild_id, application_id: c.id, bot_id: b.bot_id}
    assert {:ok, _} = rpc(c, c.owner, "InstallGuildBot", r)
    assert {:ok, %{installations: [%{history: false, send: false}]}} = list(c)
    assert {:ok, _} = rpc(c, c.owner, "InstallGuildBot", %{r | history: true})
    assert {:ok, %{installations: [%{history: true, send: false}]}} = list(c)
    remove = %I.RemoveGuildBotRequest{guild_id: c.guild_id, application_id: c.id}
    assert {:error, "permission_denied", _, _} = rpc(c, c.user, "RemoveGuildBot", remove)
    assert {:ok, _} = rpc(c, c.owner, "RemoveGuildBot", remove)
    assert {:ok, %{installations: []}} = list(c)
  end
end
