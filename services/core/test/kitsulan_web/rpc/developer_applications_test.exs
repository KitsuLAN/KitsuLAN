defmodule KitsulanWeb.Rpc.DeveloperApplicationsTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Identity.V1, as: I

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp request(ctx, token, method, data),
    do: call(ctx.conn, "kitsulan.identity.v1.IdentityService", method, data, token: token)

  defp create(ctx, token, name),
    do:
      request(ctx, token, "CreateDeveloperApplication", %I.CreateDeveloperApplicationRequest{
        name: name
      })

  defp list(ctx, token),
    do: request(ctx, token, "ListDeveloperApplications", %I.ListDeveloperApplicationsRequest{})

  defp toggle(ctx, value) do
    assert {:ok, _} =
             Kitsulan.Instance.update_settings({:panel, ctx.owner_id}, %{
               allow_user_applications: value
             })
  end

  test "по умолчанию создавать могут только администраторы", ctx do
    assert {:ok, %{can_create: false, applications: []}} = list(ctx, ctx.user)
    assert {:error, "permission_denied", _, _} = create(ctx, ctx.user, "Test")

    for name <- ["  ", "a\nb", String.duplicate("x", 81)] do
      assert {:error, "invalid_argument", _, _} = create(ctx, ctx.owner, name)
    end

    assert {:ok, %{application: %{name: "Тест"}}} = create(ctx, ctx.owner, " Тест ")
    assert {:ok, %{applications: []}} = list(ctx, ctx.user)
  end

  test "закрытие регистрации не мешает управлению, в том числе администратор не может менять чужое",
       ctx do
    toggle(ctx, true)
    assert {:ok, %{application: %{application_id: id}}} = create(ctx, ctx.user, "Builds")
    toggle(ctx, false)
    assert {:error, "permission_denied", _, _} = create(ctx, ctx.user, "Second")
    assert {:ok, %{applications: []}} = list(ctx, ctx.owner)
    rename = %I.RenameDeveloperApplicationRequest{application_id: id, name: "CI"}
    delete = %I.DeleteDeveloperApplicationRequest{application_id: id}

    assert {:error, "not_found", _, _} =
             request(ctx, ctx.owner, "RenameDeveloperApplication", rename)

    assert {:error, "not_found", _, _} =
             request(ctx, ctx.owner, "DeleteDeveloperApplication", delete)

    assert {:ok, %{application: %{name: "CI"}}} =
             request(ctx, ctx.user, "RenameDeveloperApplication", rename)

    assert {:ok, %{can_create: false, applications: [%{name: "CI", application_id: ^id}]}} =
             list(ctx, ctx.user)

    assert {:ok, _} = request(ctx, ctx.user, "DeleteDeveloperApplication", delete)
    assert {:ok, %{applications: []}} = list(ctx, ctx.user)
  end

  test "лимит на владельца", ctx do
    assert {:ok, %{limit: limit, can_create: true}} = list(ctx, ctx.owner)

    for n <- 1..limit,
        do: assert({:ok, _} = Kitsulan.DeveloperApplications.create(ctx.owner_id, to_string(n)))

    assert {:ok, %{can_create: false}} = list(ctx, ctx.owner)

    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_APPLICATION_LIMIT}, _} =
             create(ctx, ctx.owner, "extra")
  end
end
