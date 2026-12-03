defmodule KitsulanWeb.Admin.ClusterTest do
  @moduledoc "Р343: «Кластер» панели администратора — узлы, лидер, без кластера — один этот узел."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Phoenix.LiveViewTest

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup %{conn: conn, owner: token} do
    %{conn: Plug.Test.init_test_session(conn, %{"admin_token" => token})}
  end

  test "без кластера — один этот узел, он же лидер", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/admin/cluster")
    assert html =~ "Кластер выключен"
    row = view |> element("#" <> KitsulanWeb.Admin.ClusterLive.row_id(node())) |> render()
    assert row =~ "лидер"
    assert row =~ "этот"
    assert row =~ "соединения, места"
  end
end
