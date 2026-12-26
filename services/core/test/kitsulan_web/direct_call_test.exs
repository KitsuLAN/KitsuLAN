defmodule KitsulanWeb.DirectCallTest do
  @moduledoc """
  Звонок в личном канале (Р283, Р285): голос с `guild_id` 0, вызов, отказ, время вызова, конец,
  блокировка посреди звонка, звонок в `Synced`.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers, VoiceHelpers}

  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Relationship.V1, as: R
  alias Kitsulan.Voice
  alias Kitsulan.Voice.E2E.Native

  @direct "kitsulan.direct.v1.DirectService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :fake_livekit, :direct_channel]

  # Барсук (владелец) открыл личный канал с лисой: ему канал виден, ей — нет.
  defp direct_channel(%{conn: conn} = ctx) do
    request = %D.OpenDirectChannelRequest{user_id: ctx.user_id}

    {:ok, %{channel: channel}} =
      call(conn, @direct, "OpenDirectChannel", request, token: ctx.owner)

    {:ok, dm: channel.channel_id}
  end

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id

  defp register_wolf(conn, ctx) do
    invite = %G.CreateInviteRequest{guild_id: ctx.guild_id}

    {:ok, %{invite: %{code: code}}} =
      call(conn, "kitsulan.guild.v1.GuildService", "CreateInvite", invite, token: ctx.owner)

    register = %Id.RegisterRequest{
      username: "wolf",
      password: "пароль-волка",
      instance_invite: code
    }

    {:ok, wolf} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)
    wolf
  end

  defp group(ctx) do
    wolf = register_wolf(ctx.conn, ctx)
    id = Kitsulan.Snowflake.next_id()
    Kitsulan.Messages.Stream.insert!(id, :direct)
    Kitsulan.Repo.insert_all("direct_groups", [%{id: id, owner_id: ctx.owner_id}])

    Kitsulan.Repo.insert_all(
      "direct_group_members",
      for(
        uid <- [ctx.owner_id, ctx.user_id, wolf.user.user_id],
        do: %{channel_id: id, user_id: uid, history_floor: 1}
      )
    )

    {%{ctx | dm: id}, wolf}
  end

  test "группа: тихий вход, адресный вызов, отказ, все и конец без ответа", ctx do
    {ctx, wolf} = group(ctx)
    {owner, _, _} = sync(ctx.port, ctx.owner)
    {owner, server} = enter(owner, ctx, ctx.port, ctx.owner)
    {owner, view} = call_until(owner, &(in_voice(&1) == [ctx.owner_id]))
    assert view.message_id > 0
    assert view.ringing == []
    assert {:ok, true} = Kitsulan.Direct.check_call(ctx.dm, ctx.owner_id)
    request = %D.RingDirectCallRequest{channel_id: ctx.dm, user_ids: [ctx.user_id]}
    assert {:ok, _} = call(ctx.conn, @direct, "RingDirectCall", request, token: ctx.owner)
    {owner, _} = call_until(owner, &(&1.ringing == [ctx.user_id]))
    {:ok, _} = stop_ringing(ctx.conn, ctx, ctx.user, [])
    {owner, _} = call_until(owner, &(&1.ringing == []))
    {:ok, _} = ring(ctx.conn, ctx, ctx.owner)

    {owner, _} =
      call_until(owner, &(Enum.sort(&1.ringing) == Enum.sort([ctx.user_id, wolf.user.user_id])))

    {:ok, _} = stop_ringing(ctx.conn, ctx, ctx.owner, [ctx.user_id, wolf.user.user_id])
    {owner, _} = call_until(owner, &(&1.ringing == []))

    {:ok, _} =
      call(
        ctx.conn,
        "kitsulan.settings.v1.SettingsService",
        "SetUserSettings",
        %Kitsulan.Settings.V1.SetUserSettingsRequest{incoming_call_flags: 16},
        token: ctx.user
      )

    {:ok, _} = ring(ctx.conn, ctx, ctx.owner)
    {owner, _} = call_until(owner, &(&1.ringing == [wolf.user.user_id]))
    owner = leave(owner, server.connection_id)
    assert {_, %{channel_id: id}} = next_ephemeral(owner, :direct_call_ended)
    assert id == ctx.dm
  end

  test "группа: три подключения, новая сессия, исключение и блокировка", ctx do
    {ctx, wolf} = group(ctx)
    {owner, _, _} = sync(ctx.port, ctx.owner)
    {fox, _, _} = sync(ctx.port, ctx.user)
    {third, _, _} = sync(ctx.port, wolf.session.token)
    {owner, server} = enter(owner, ctx, ctx.port, ctx.owner)
    assert server.e2ee
    assert "screen_share" in claims(server.token)["video"]["canPublishSources"]
    enter(fox, ctx, ctx.port, ctx.user)
    enter(third, %{ctx | user_id: wolf.user.user_id}, ctx.port, wolf.session.token)
    {owner, view} = call_until(owner, &(length(&1.voice_states) == 3))
    {_, synced, _} = sync(ctx.port, ctx.user)
    assert synced.direct_calls == [view]
    id = fake_node("Хельсинки").node.id
    assert {:ok, _} = region(ctx, ctx.user, id)
    {owner, _} = call_until(owner, &(&1.voice_node == id))
    assert {:error, "resource_exhausted", _, _} = region(ctx, ctx.owner, 0)
    Kitsulan.Direct.Groups.change(ctx.owner_id, ctx.dm, {:remove_user, wolf.user.user_id})
    {owner, _} = call_until(owner, &(length(&1.voice_states) == 2))
    channel = %{guild_id: 0, channel_id: ctx.dm}
    assert {:ok, chain} = Voice.call_chain(channel, ctx.owner_id, 0, 0)
    assert wolf.user.user_id in chain.departed
    assert {:error, _} = Voice.call_chain(channel, wolf.user.user_id, 0, 0)
    block = %R.SetBlockedRequest{user_id: ctx.user_id, blocked: true}

    {:ok, _} =
      call(ctx.conn, "kitsulan.relationship.v1.RelationshipService", "SetBlocked", block,
        token: ctx.owner
      )

    call_until(owner, &(in_voice(&1) == [ctx.owner_id]))
    assert {:ok, false} = Kitsulan.Direct.check_call(ctx.dm, ctx.user_id)
    assert {:error, _} = Voice.call_chain(channel, ctx.user_id, 0, 0)
  end

  # --- Помощники ---

  # Звонок в личном шифруется всегда (Ш7д): вход — с блоком журнала; `token` nil — без блока.
  defp join(client, ctx, token, connection_id \\ 0) do
    block =
      if token do
        user_id = if token == ctx.owner, do: ctx.owner_id, else: ctx.user_id
        e2e_join_block(ctx.conn, token, 0, ctx.dm, Native.client_new(user_id, token))
      else
        ""
      end

    frame = %GW.UpdateVoiceState{
      guild_id: 0,
      channel_id: ctx.dm,
      connection_id: connection_id,
      e2e_block: block
    }

    send_kind(client, :update_voice_state, frame)
  end

  defp leave(client, connection_id) do
    frame = %GW.UpdateVoiceState{guild_id: 0, channel_id: 0, connection_id: connection_id}
    send_kind(client, :update_voice_state, frame)
  end

  # Вошёл и LiveKit подтвердил: `{клиент, сведения}`.
  defp enter(client, ctx, port, token) do
    client = join(client, ctx, token)
    {client, server} = next_ephemeral(client, :voice_server_updated)
    token = claims(server.token)
    webhook(port, "participant_joined", token["video"]["room"], token["sub"], token["attributes"])
    {client, server}
  end

  defp ring(conn, ctx, token),
    do:
      call(conn, @direct, "RingDirectCall", %D.RingDirectCallRequest{channel_id: ctx.dm},
        token: token
      )

  defp stop_ringing(conn, ctx, token, user_ids) do
    request = %D.StopDirectCallRingingRequest{channel_id: ctx.dm, user_ids: user_ids}
    call(conn, @direct, "StopDirectCallRinging", request, token: token)
  end

  # Звонок, каким его увидел клиент, когда он стал таким, как ждём.
  defp call_until(client, check, timeout \\ 2_000) do
    case next_ephemeral(client, :direct_call_updated, timeout) do
      {client, :timeout} ->
        flunk("звонок не дошёл до нужного вида: #{inspect(client)}")

      {client, %{call: call}} ->
        if check.(call), do: {client, call}, else: call_until(client, check, timeout)
    end
  end

  defp in_voice(call), do: call.voice_states |> Enum.map(& &1.user_id) |> Enum.sort()

  # Следующее долговечное событие вида `kind` (пропуская прочие).
  defp event_until(client, kind) do
    case next_event(client) do
      {_client, :timeout} -> flunk("нет события #{kind}")
      {client, %{kind: {:event, %{kind: {^kind, event}}}}} -> {client, event}
      {client, _other} -> event_until(client, kind)
    end
  end

  # --- Тесты ---

  defp region(ctx, token, node, latencies \\ []) do
    request = %D.SetDirectCallRegionRequest{
      channel_id: ctx.dm,
      voice_node: node,
      node_latencies: latencies
    }

    call(ctx.conn, @direct, "SetDirectCallRegion", request, token: token)
  end

  test "регион меняет подключённый участник для обоих, с общей паузой", %{port: port} = ctx do
    other = fake_node("Хельсинки")
    id = other.node.id
    {owner, _, _} = sync(port, ctx.owner)
    {fox, _, _} = sync(port, ctx.user)
    {owner, first} = enter(owner, ctx, port, ctx.owner)
    {:ok, _} = ring(ctx.conn, ctx, ctx.owner)
    assert {:error, "permission_denied", _, _} = region(ctx, ctx.user, id)
    {fox, second} = enter(fox, ctx, port, ctx.user)
    {fox, before} = call_until(fox, &(length(&1.voice_states) == 2))
    assert before.voice_node == 0
    assert {:error, "invalid_argument", _, _} = region(ctx, ctx.owner, 999)
    assert {:ok, _} = region(ctx, ctx.user, id)

    for {client, previous} <- [{owner, first}, {fox, second}] do
      {client, moved} = next_ephemeral(client, :voice_server_updated)
      assert moved.connection_id == previous.connection_id
      assert moved.e2ee
      assert claims(moved.token)["iss"] == other.node.key
      assert claims(moved.token)["sub"] == claims(previous.token)["sub"]
      {_, after_move} = call_until(client, &(&1.voice_node == id))
      assert after_move == %{before | voice_node: id}
    end

    {_, synced, _} = sync(port, ctx.owner)
    assert [%{voice_node: ^id}] = synced.direct_calls
    assert {:ok, _} = region(ctx, ctx.owner, id)
    assert {:error, "resource_exhausted", _, _} = region(ctx, ctx.owner, 0)
    assert {:error, "resource_exhausted", _, _} = region(ctx, ctx.user, 1)
  end

  test "ручной выбор текущего узла, возврат к автоматическому по задержке", %{port: port} = ctx do
    other = fake_node("Второй")
    {owner, _, _} = sync(port, ctx.owner)
    {owner, first} = enter(owner, ctx, port, ctx.owner)
    {owner, _} = call_until(owner, &(length(&1.voice_states) == 1))
    assert {:ok, _} = region(ctx, ctx.owner, 1)
    {owner, _} = call_until(owner, &(&1.voice_node == 1))
    assert {_, :timeout} = next_ephemeral(owner, :voice_server_updated, 100)
    {:ok, pid} = Kitsulan.Direct.Server.running_local(ctx.dm)

    :sys.replace_state(pid, fn state ->
      update_in(state.call.region_changed_at, &(&1 - 30_000))
    end)

    latency = %D.SetDirectCallRegionRequest.Latency{node_id: other.node.id, rtt_ms: 10}
    assert {:ok, _} = region(ctx, ctx.owner, 0, [latency])
    {owner, moved} = next_ephemeral(owner, :voice_server_updated)
    assert moved.connection_id == first.connection_id
    assert claims(moved.token)["iss"] == other.node.key
    {_, _} = call_until(owner, &(&1.voice_node == 0))
  end

  test "аварийный перенос снимает выбор, следующий звонок без паузы", %{port: port} = ctx do
    other = fake_node("Резерв")
    {owner, _, _} = sync(port, ctx.owner)
    {owner, first} = enter(owner, ctx, port, ctx.owner)
    {owner, _} = call_until(owner, &(length(&1.voice_states) == 1))
    assert {:ok, _} = region(ctx, ctx.owner, other.node.id)
    {owner, _} = call_until(owner, &(&1.voice_node == other.node.id))
    :ok = Voice.Nodes.delete(:cli, other.node.id)
    {owner, restored} = next_ephemeral(owner, :voice_server_updated)
    assert restored.endpoint == first.endpoint
    {owner, _} = call_until(owner, &(&1.voice_node == 0))
    owner = leave(owner, first.connection_id)
    {owner, _} = next_ephemeral(owner, :direct_call_ended)
    {owner, _} = enter(owner, ctx, port, ctx.owner)
    {_, fresh} = call_until(owner, &(length(&1.voice_states) == 1))
    assert fresh.voice_node == 0
    assert {:ok, _} = region(ctx, ctx.owner, 1)
  end

  test "для личного звонка берётся свой звук", ctx do
    {:ok, global} = Voice.EntranceSounds.upload(ctx.owner_id, "global", entrance_wav(120))
    {:ok, dm} = Voice.EntranceSounds.upload(ctx.owner_id, "dm", entrance_wav(150))
    {:ok, _} = Voice.EntranceSounds.choose(ctx.owner_id, "global", global.id)
    {:ok, _} = Voice.EntranceSounds.choose(ctx.owner_id, "dms", dm.id)
    {owner, _, _} = sync(ctx.port, ctx.owner)
    {owner, _} = enter(owner, ctx, ctx.port, ctx.owner)
    {_, event} = next_ephemeral(owner, :entrance_sound_play)
    assert {event.guild_id, event.channel_id, event.sound_id} == {0, ctx.dm, dm.id}
  end

  test "первое открытие ЛС доставляет тихий звонок после канала на все сессии", ctx do
    {owner, _, _} = sync(ctx.port, ctx.owner)
    {fox, _, _} = sync(ctx.port, ctx.user)
    {other, _, _} = sync(ctx.port, ctx.user)
    {owner, _} = enter(owner, ctx, ctx.port, ctx.owner)
    {owner, active} = call_until(owner, &(in_voice(&1) == [ctx.owner_id]))
    assert active.ringing == []
    request = %D.OpenDirectChannelRequest{user_id: ctx.owner_id}
    {:ok, _} = call(ctx.conn, @direct, "OpenDirectChannel", request, token: ctx.user)

    [fox, _] =
      for client <- [fox, other] do
        {client, created} = event_until(client, :direct_channel_created)
        assert created.channel.channel_id == ctx.dm
        {client, snapshot} = next_ephemeral(client, :direct_call_updated)
        assert snapshot.call == active
        client
      end

    enter(fox, ctx, ctx.port, ctx.user)
    {_, joined} = call_until(owner, &(length(&1.voice_states) == 2))
    assert joined.ringing == []
  end

  test "вызов, вход второго, звонок в Synced, конец", %{conn: conn, port: port} = ctx do
    {owner, _, _} = sync(port, ctx.owner)
    {fox, _, _} = sync(port, ctx.user)

    # Звонящий входит в голос канала: комната — сообщество 0.
    {owner, server} = enter(owner, ctx, port, ctx.owner)
    assert {server.guild_id, server.channel_id} == {0, ctx.dm}
    token = claims(server.token)
    assert token["video"]["room"] == Voice.room({:direct, ctx.dm}, ctx.dm)
    assert "camera" in token["video"]["canPublishSources"]

    # Вызов: лисе канал становится виден, в истории — запись о звонке, звонок звенит ей.
    {:ok, _} = ring(conn, ctx, ctx.owner)
    {fox, created} = next_event(fox)

    assert {:event, %{kind: {:direct_channel_created, %{channel: %{channel_id: dm}}}}} =
             created.kind

    assert dm == ctx.dm
    {fox, %{message: record}} = event_until(fox, :message_created)

    assert {record.kind, record.author_id, record.content} ==
             {:MESSAGE_KIND_CALL, ctx.owner_id, ""}

    assert record.call.ended_at_ms == 0
    {fox, call} = call_until(fox, &(&1.ringing == [ctx.user_id]))
    assert {call.channel_id, call.message_id} == {ctx.dm, record.message_id}
    assert in_voice(call) == [ctx.owner_id]
    assert hd(call.voice_states).guild_id == 0
    {owner, _} = call_until(owner, &(&1.ringing == [ctx.user_id]))

    # Лиса принимает: входит — вызов гаснет, оба в голосе.
    {fox, fox_server} = enter(fox, ctx, port, ctx.user)
    {fox, call} = call_until(fox, &(in_voice(&1) == Enum.sort([ctx.owner_id, ctx.user_id])))
    assert call.ringing == []

    # Новая сессия видит звонок сразу.
    {_, synced, _} = sync(port, ctx.owner)
    assert [%GW.DirectCall{channel_id: dm, ringing: []}] = synced.direct_calls
    assert dm == ctx.dm

    # Запись не удалить.
    delete = %Kitsulan.Message.V1.DeleteMessagesRequest{
      channel_id: ctx.dm,
      message_ids: [record.message_id]
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, "kitsulan.message.v1.MessageService", "DeleteMessages", delete,
               token: ctx.owner
             )

    # Оба вышли — звонок кончился, в записи — оба и время конца.
    owner = leave(owner, server.connection_id)
    _fox = leave(fox, fox_server.connection_id)
    {owner, %{message: ended}} = event_until(owner, :message_updated)
    assert ended.message_id == record.message_id
    assert Enum.sort(ended.call.participant_ids) == Enum.sort([ctx.owner_id, ctx.user_id])
    assert ended.call.ended_at_ms > 0
    assert {_owner, %{channel_id: dm}} = next_ephemeral(owner, :direct_call_ended)
    assert dm == ctx.dm
  end

  test "отказ и время вызова: звонок без голоса кончается", %{conn: conn, port: port} = ctx do
    previous = Application.get_env(:kitsulan, :voice)
    Application.put_env(:kitsulan, :voice, Keyword.put(previous, :ring_ms, 200))
    on_exit(fn -> Application.put_env(:kitsulan, :voice, previous) end)

    {owner, _, _} = sync(port, ctx.owner)
    {fox, _, _} = sync(port, ctx.user)

    # Отказ: лиса перестала звонить себе — никого в голосе, никому не звенит.
    {:ok, _} = ring(conn, ctx, ctx.owner)
    {fox, _} = call_until(fox, &(&1.ringing == [ctx.user_id]))
    {:ok, _} = stop_ringing(conn, ctx, ctx.user, [])
    assert {fox, %{channel_id: _}} = next_ephemeral(fox, :direct_call_ended)

    # Никто не ответил за отведённое время: в записи никого — лиса звонок пропустила.
    {:ok, _} = ring(conn, ctx, ctx.owner)
    {owner, _} = call_until(owner, &(&1.ringing == [ctx.user_id]))
    {owner, %{message: missed}} = event_until(owner, :message_updated)
    assert {missed.call.participant_ids, missed.call.ended_at_ms > 0} == {[], true}
    assert {owner, %{channel_id: _}} = next_ephemeral(owner, :direct_call_ended, 2_000)

    # Звонящий в голосе: отмена вызова звонок не кончает.
    {owner, _server} = enter(owner, ctx, port, ctx.owner)
    {:ok, _} = ring(conn, ctx, ctx.owner)
    {owner, _} = call_until(owner, &(&1.ringing == [ctx.user_id]))
    {:ok, _} = stop_ringing(conn, ctx, ctx.owner, [ctx.user_id])
    {_owner, call} = call_until(owner, &(&1.ringing == [] and in_voice(&1) == [ctx.owner_id]))
    assert call.channel_id == ctx.dm
    _ = fox
  end

  test "нельзя писать — нельзя и звонить; блокировка посреди звонка его закрывает",
       %{conn: conn, port: port} = ctx do
    {owner, _, _} = sync(port, ctx.owner)

    {owner, _server} = enter(owner, ctx, port, ctx.owner)
    {owner, _} = call_until(owner, &(in_voice(&1) == [ctx.owner_id]))

    block = %R.SetBlockedRequest{user_id: ctx.owner_id, blocked: true}

    {:ok, _} =
      call(conn, "kitsulan.relationship.v1.RelationshipService", "SetBlocked", block,
        token: ctx.user
      )

    # Звонящего выбило: звонок кончился.
    assert {owner, %{channel_id: dm}} = next_ephemeral(owner, :direct_call_ended)
    assert dm == ctx.dm

    assert {:error, "permission_denied", _, _} = ring(conn, ctx, ctx.owner)

    owner = join(owner, ctx, nil)

    assert {_owner, %{reason: :VOICE_REJECT_REASON_PERMISSION_DENIED, guild_id: 0}} =
             next_ephemeral(owner, :voice_rejected)
  end
end
