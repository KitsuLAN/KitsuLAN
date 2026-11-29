defmodule KitsulanWeb.GatewayClientUpdateTest do
  @moduledoc "Р279: новая сборка веб-клиента на сервере — открытым страницам `ClientUpdate`."
  use KitsulanWeb.ConnCase, async: false

  import ExUnit.CaptureIO
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.{Audit, ClientBuild}

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :build_file]

  defp build_file(%{tmp_dir: dir}) do
    path = Path.join(dir, "kitsulan-build.json")
    Application.put_env(:kitsulan, :client_build_file, path)

    on_exit(fn ->
      Application.delete_env(:kitsulan, :client_build_file)
      ClientBuild.check()
    end)

    {:ok, build_path: path}
  end

  defp cli(args), do: capture_io(fn -> Kitsulan.AdminCLI.main(args) end)

  @tag :tmp_dir
  test "выложили сборку — открытым страницам обычное обновление, новым — номер в Synced",
       %{port: port} = ctx do
    assert cli(["clients-update"]) =~ "не известна"
    {fox, %{client_build: ""}, _} = sync(port, ctx.user)

    File.write!(ctx.build_path, ~s({"build": "abc123.1"}))
    assert ClientBuild.check() == "abc123.1"
    {fox, %{build: "abc123.1", urgent: false}} = next_ephemeral(fox, :client_update)

    {_owner, %{client_build: "abc123.1"}, _} = sync(port, ctx.owner)

    # Та же сборка — молчим; администратор просит сразу — срочное.
    assert ClientBuild.check() == "abc123.1"
    assert {fox, :timeout} = next_ephemeral(fox, :client_update, 300)
    assert cli(["clients-update", "--now"]) =~ "abc123.1, сразу"
    {_fox, %{build: "abc123.1", urgent: true}} = next_ephemeral(fox, :client_update)

    assert [%{kind: "clients.update", source: :cli} | _] = Audit.instance_entries(1)
  end
end
