defmodule KitsulanWeb.TelemetryTest do
  @moduledoc """
  Р339: метрики для Prometheus — замеры опросчика, команды RPC, Resume; чужой путь — 404. Р367: байты
  кадров шлюза по видам.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Instance.V1, as: Inst

  @peep KitsulanWeb.Telemetry.Peep

  setup_all :start_gateway
  setup :put_client_ip

  defp scrape(path \\ "/metrics") do
    Phoenix.ConnTest.build_conn(:get, path)
    |> Peep.Plug.call(Peep.Plug.init(peep_worker: @peep, on_unmatched_path: :halt))
  end

  test "замеры, RPC и Resume — в выдаче /metrics", %{conn: conn} do
    KitsulanWeb.Telemetry.measure()

    {:ok, _} =
      call(
        conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Inst.GetInstanceInfoRequest{}
      )

    :telemetry.execute([:kitsulan, :gateway, :resume], %{count: 1}, %{result: :invalid})

    response = scrape()
    assert response.status == 200
    body = response.resp_body

    for gauge <-
          ~w(vm_memory_total vm_system_counts_process_count kitsulan_gateway_connections kitsulan_gateway_sessions kitsulan_processes_guilds
                    kitsulan_processes_direct kitsulan_processes_member_lists kitsulan_voice_participants) do
      assert body =~ ~r/^#{gauge} \d+$/m, "нет #{gauge}"
    end

    procedure = "kitsulan.instance.v1.InstanceService/GetInstanceInfo"
    assert body =~ ~s(kitsulan_rpc_stop_duration_bucket{procedure="#{procedure}",le="+Inf"} )

    assert body =~
             ~r/^kitsulan_rpc_stop_count\{procedure="#{Regex.escape(procedure)}",status="200"\} \d+$/m

    assert body =~ ~r/^kitsulan_gateway_resume_count\{result="invalid"\} \d+$/m
  end

  describe "шлюз" do
    setup [:reset_runtime, :gateway_world]

    test "кадры: байты и число по видам в обе стороны, у события — вид события",
         %{conn: conn, port: port} = ctx do
      {client, _, _} = sync(port, ctx.owner)
      say(conn, ctx.owner, ctx.public, "замер")
      {_client, _event} = next_event(client)

      body = scrape().resp_body

      for {direction, kind} <- [out: "hello", out: "synced", out: "message_created", in: "sync"] do
        assert body =~ ~r/^kitsulan_gateway_frame_#{direction}_bytes\{kind="#{kind}"\} [1-9]\d*$/m,
               "нет байтов #{direction} #{kind}"

        assert body =~ ~r/^kitsulan_gateway_frame_#{direction}_count\{kind="#{kind}"\} [1-9]\d*$/m,
               "нет числа #{direction} #{kind}"
      end
    end
  end

  test "на порту метрик — только /metrics" do
    [listener] = KitsulanWeb.Telemetry.listener(port: 0, ip: {127, 0, 0, 1})
    {:ok, _} = ThousandIsland.listener_info(server = start_supervised!(listener))
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    base = "http://127.0.0.1:#{port}"

    assert %{status: 200, body: body} = Req.get!(base <> "/metrics", retry: false)
    assert body =~ "# TYPE vm_memory_total gauge"
    assert Req.get!(base <> "/", retry: false).status == 404
    assert Req.get!(base <> "/health", retry: false).status == 404
    assert KitsulanWeb.Telemetry.listener([]) == []
  end
end
