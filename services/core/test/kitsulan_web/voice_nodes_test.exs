defmodule KitsulanWeb.VoiceNodesTest do
  @moduledoc """
  Р341: голосовые узлы — звонок на самом быстром узле и весь на нём, узел канала, «только
  зашифрованные», вебхук узла, переезд звонка с упавшего узла, узлы в панели.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import KitsulanWeb.{GatewayHelpers, RpcHelpers, VoiceHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Voice
  alias Kitsulan.Voice.Nodes

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :fake_livekit, :voice_channel]

  defp voice_channel(%{conn: conn} = ctx) do
    request = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_VOICE,
      name: "голос"
    }

    {:ok, %{channel: channel}} = call(conn, @guilds, "CreateChannel", request, token: ctx.owner)
    {:ok, voice: channel.channel_id}
  end

  # --- Помощники ---

  defp join(client, ctx, latencies) do
    frame = %GW.UpdateVoiceState{
      guild_id: ctx.guild_id,
      channel_id: ctx.voice,
      node_latencies:
        for(
          {node_id, rtt_ms} <- latencies,
          do: %GW.VoiceNodeLatency{node_id: node_id, rtt_ms: rtt_ms}
        )
    }

    send_kind(client, :update_voice_state, frame)
  end

  defp leave(client, ctx) do
    send_kind(client, :update_voice_state, %GW.UpdateVoiceState{guild_id: ctx.guild_id})
  end

  defp server(client) do
    {client, server} = next_ephemeral(client, :voice_server_updated)
    assert %GW.VoiceServerUpdated{} = server
    {client, server}
  end

  defp update_channel(ctx, fields) do
    request =
      struct(%G.UpdateChannelRequest{guild_id: ctx.guild_id, channel_id: ctx.voice}, fields)

    call(ctx.conn, @guilds, "UpdateChannel", request, token: ctx.owner)
  end

  defp builtin_port do
    "http://127.0.0.1:" <> port = Application.get_env(:kitsulan, :voice)[:url]
    String.to_integer(port)
  end

  defp probe do
    Voice.probe_now()
    eventually(fn -> :sys.get_state(Voice).probe == nil end)
  end

  defp eventually(fun, tries \\ 80) do
    case fun.() do
      result when result in [nil, false, []] and tries > 0 ->
        Process.sleep(25)
        eventually(fun, tries - 1)

      result ->
        result
    end
  end

  # --- Тесты ---

  test "звонок — на самом быстром узле; кто вошёл следом — туда же; пустой канал выбирает заново",
       %{port: port} = ctx do
    de = fake_node("Германия", emoji: "🇩🇪", e2ee_only: false)
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    fox = join(fox, ctx, [{Nodes.builtin_id(), 90}, {de.node.id, 15}])
    {fox, server} = server(fox)
    assert server.endpoint == "ws://127.0.0.1:#{de.port}"
    token = claims(server.token)
    assert token["iss"] == de.node.key

    # Вебхук узла подтверждает вход; тот же вход «со встроенного» — не в счёт.
    room = token["video"]["room"]
    webhook(port, "participant_joined", room, token["sub"], token["attributes"])
    assert {owner, :timeout} = next_ephemeral(owner, :voice_state_updated, 300)

    node_webhook(
      {de.node.key, de.node.secret},
      port,
      "participant_joined",
      room,
      token["sub"],
      token["attributes"]
    )

    {owner, %{state: %{channel_id: channel}}} = next_ephemeral(owner, :voice_state_updated)
    assert channel == ctx.voice

    # Звонок уже на «Германии» — второй вошедший туда же, хоть ему и ближе «Основной».
    owner = join(owner, ctx, [{Nodes.builtin_id(), 5}, {de.node.id, 200}])
    {owner, server} = server(owner)
    assert server.endpoint == "ws://127.0.0.1:#{de.port}"

    # Все вышли — канал выбирает узел заново.
    fox = leave(fox, ctx)
    owner = leave(owner, ctx)

    eventually(fn ->
      {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
      state.voice.calls == %{}
    end)

    _ = fox

    owner = join(owner, ctx, [{Nodes.builtin_id(), 5}, {de.node.id, 200}])
    {_owner, server} = server(owner)
    assert server.endpoint == "ws://127.0.0.1:#{builtin_port()}"
  end

  test "узел канала; «только зашифрованные» — мимо канала без шифрования; узлы в GetInstanceInfo",
       %{port: port} = ctx do
    secure = fake_node("Только своё", emoji: "🇫🇮")
    open = fake_node("Открытый", e2ee_only: false)

    {:error, "invalid_argument", error, _} = update_channel(ctx, voice_node: secure.node.id)
    assert error.message =~ "только зашифрованные"
    assert {:error, "invalid_argument", _, _} = update_channel(ctx, voice_node: 42)

    # Закреплённый узел — даже если клиенту ближе другой.
    {:ok, %{channel: channel}} = update_channel(ctx, voice_node: open.node.id)
    assert channel.voice_node == open.node.id

    {fox, _, _} = sync(port, ctx.user)
    fox = join(fox, ctx, [{Nodes.builtin_id(), 3}])
    {fox, server} = server(fox)
    assert server.endpoint == "ws://127.0.0.1:#{open.port}"

    # «Автоматически»: «только зашифрованные» не годятся, ближайший из годных — «Основной».
    fox = leave(fox, ctx)
    {:ok, %{channel: channel}} = update_channel(ctx, voice_node: 0)
    assert channel.voice_node == 0

    eventually(fn ->
      {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
      state.voice.calls == %{}
    end)

    fox = join(fox, ctx, [{secure.node.id, 1}, {Nodes.builtin_id(), 50}])
    {_fox, server} = server(fox)
    assert server.endpoint == "ws://127.0.0.1:#{builtin_port()}"

    # Шифрование с узлом «только зашифрованных» — можно; выключить шифрование при нём — нельзя.
    {:ok, %{channel: channel}} = update_channel(ctx, e2ee: true, voice_node: secure.node.id)
    assert channel.voice_node == secure.node.id
    assert {:error, "invalid_argument", _, _} = update_channel(ctx, e2ee: false)

    {:ok, info} =
      call(
        ctx.conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Inst.GetInstanceInfoRequest{}
      )

    assert [builtin, first, second] = info.voice_nodes
    assert builtin.node_id == Nodes.builtin_id() and not builtin.e2ee_only
    assert {first.name, first.emoji, first.e2ee_only} == {"Только своё", "🇫🇮", true}
    assert second.probe_url == "http://127.0.0.1:#{open.port}"
  end

  test "узел упал — звонок переезжает на другой узел с тем же каналом и подключением",
       %{port: port} = ctx do
    de = fake_node("Германия", e2ee_only: false)
    {fox, _, _} = sync(port, ctx.user)

    fox = join(fox, ctx, [{de.node.id, 10}])
    {fox, server} = server(fox)
    assert server.endpoint == "ws://127.0.0.1:#{de.port}"

    # Узел жив — звонок на месте.
    probe()
    assert {fox, :timeout} = next_ephemeral(fox, :voice_server_updated, 200)

    # Узел не отвечает три проверки подряд — упал: звонок — на «Основной».
    :ok = Supervisor.stop(de.server)
    probe()
    probe()
    assert Nodes.up?(de.node.id)
    probe()
    refute Nodes.up?(de.node.id)

    {_fox, moved} = server(fox)
    assert moved.channel_id == ctx.voice and moved.connection_id == server.connection_id
    assert moved.endpoint == "ws://127.0.0.1:#{builtin_port()}"
    assert claims(moved.token)["iss"] == elem(Kitsulan.Voice.Keys.get(), 0)
  end

  test "вебхук чужим ключом — 401; удалённый узел — канал «Автоматически»", %{port: port} = ctx do
    response =
      node_webhook(
        {"node_unknown", "secret"},
        port,
        "participant_joined",
        "kl-x-1-2",
        "user_1_2",
        %{}
      )

    assert response.status == 401

    node = fake_node("Временный", e2ee_only: false)
    {:ok, %{channel: channel}} = update_channel(ctx, voice_node: node.node.id)
    assert channel.voice_node == node.node.id

    :ok = Nodes.delete(:cli, node.node.id)
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    assert KitsulanWeb.Rpc.Proto.channel(state.channels[ctx.voice]).voice_node == 0
    assert update_channel(ctx, e2ee: true) |> elem(0) == :ok
  end

  test "узел в панели: проверки, код настройки, новый ключ, журнал" do
    assert {:error, %{field_violations: [%{field: "url"}]}} =
             Nodes.create(:cli, %{name: "Без адреса", url: "voice.example"})

    assert {:error, %{field_violations: [%{field: "name"}]}} =
             Nodes.create(:cli, %{name: " ", url: "https://a.example"})

    {:ok, node} =
      Nodes.create(:cli, %{name: "Финляндия", emoji: "🇫🇮", url: "https://voice.example.org/"})

    assert node.url == "https://voice.example.org" and
             node.public_url == "wss://voice.example.org"

    assert node.e2ee_only and node.enabled

    assert {:error, %{field_violations: [%{field: "url"}]}} =
             Nodes.create(:cli, %{name: "Двойник", url: "https://voice.example.org"})

    "klvn1." <> payload = Nodes.setup_code(node, "https://chat.example.org/")

    assert payload |> Base.url_decode64!(padding: false) |> Jason.decode!() == %{
             "core" => "https://chat.example.org",
             "key" => node.key,
             "secret" => node.secret
           }

    {:ok, rotated} = Nodes.rotate(:cli, node.id)
    assert rotated.key != node.key and rotated.secret != node.secret
    assert Nodes.by_key(node.key) == nil

    {:ok, updated} = Nodes.update(:cli, node.id, %{enabled: false, e2ee_only: false})
    refute updated.enabled
    refute Enum.any?(Nodes.public_list(), &(&1.node_id == node.id))

    kinds =
      Kitsulan.Repo.all(
        from a in "audit_log", where: a.target_id == ^node.id, select: a.kind, order_by: a.id
      )

    assert kinds == ~w(voice_node.create voice_node.rotate voice_node.update)
  end
end
