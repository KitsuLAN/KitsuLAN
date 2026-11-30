defmodule KitsulanWeb.FakeLiveKit do
  @moduledoc "Поддельный LiveKit для тестов голоса: Server API (Twirp) по комнатам из `Agent`."
  import Plug.Conn

  def init(opts), do: opts

  def call(%{path_info: ["twirp", "livekit.RoomService", method]} = conn, _opts) do
    {:ok, body, conn} = read_body(conn)
    body = Jason.decode!(body)
    auth = conn |> get_req_header("authorization") |> List.first()
    # Вызов в фоне мог прийти уже после теста.
    rooms =
      if Process.whereis(:fake_livekit) do
        Agent.update(:fake_livekit, &%{&1 | calls: &1.calls ++ [{method, body, auth}]})
        Agent.get(:fake_livekit, & &1.rooms)
      else
        %{}
      end

    reply =
      case method do
        "ListRooms" -> %{"rooms" => for(name <- Map.keys(rooms), do: %{"name" => name})}
        "ListParticipants" -> %{"participants" => Map.get(rooms, body["room"], [])}
        _ -> %{}
      end

    conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(reply))
  end
end

defmodule KitsulanWeb.VoiceTest do
  @moduledoc "Ш7а: голос — вход и токен LiveKit, подтверждение вебхуком, флаги, модерация, сверка."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.Voice
  alias Kitsulan.Voice.LiveKit

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :fake_livekit, :voice_channel]

  defp fake_livekit(_ctx) do
    {:ok, _} = Agent.start_link(fn -> %{calls: [], rooms: %{}} end, name: :fake_livekit)
    {:ok, server} = Bandit.start_link(plug: KitsulanWeb.FakeLiveKit, port: 0, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    previous = Application.get_env(:kitsulan, :voice)

    Application.put_env(
      :kitsulan,
      :voice,
      Keyword.merge(previous,
        url: "http://127.0.0.1:#{port}",
        public_url: "ws://127.0.0.1:#{port}"
      )
    )

    on_exit(fn ->
      Application.put_env(:kitsulan, :voice, previous)
      :sys.replace_state(Voice, &%{&1 | claims: %{}, failures: 0})
    end)

    :ok
  end

  defp voice_channel(%{conn: conn} = ctx) do
    create = fn name, extra ->
      request =
        struct(
          %G.CreateChannelRequest{guild_id: ctx.guild_id, kind: :CHANNEL_KIND_VOICE, name: name},
          extra
        )

      {:ok, %{channel: channel}} = call(conn, @guilds, "CreateChannel", request, token: ctx.owner)
      channel.channel_id
    end

    {:ok, voice: create.("голос", []), small: create.("на двоих", user_limit: 1)}
  end

  # --- Помощники ---

  defp join(client, ctx, channel, connection_id \\ 0, flags \\ []) do
    frame =
      struct(
        %GW.UpdateVoiceState{
          guild_id: ctx.guild_id,
          channel_id: channel,
          connection_id: connection_id
        },
        flags
      )

    send_kind(client, :update_voice_state, frame)
  end

  defp claims(token) do
    [_, payload, _] = String.split(token, ".")
    payload |> Base.url_decode64!(padding: false) |> Jason.decode!()
  end

  defp webhook(port, event, room, identity, attributes) do
    body =
      Jason.encode!(%{
        "event" => event,
        "id" => Ecto.UUID.generate(),
        "room" => %{"name" => room},
        "participant" => %{"identity" => identity, "attributes" => attributes}
      })

    {key, secret} = Kitsulan.Voice.Keys.get()
    hash = Base.encode64(:crypto.hash(:sha256, body))
    now = System.system_time(:second)
    header = Base.url_encode64(~s({"alg":"HS256","typ":"JWT"}), padding: false)

    payload =
      Base.url_encode64(Jason.encode!(%{"iss" => key, "sha256" => hash, "exp" => now + 300}),
        padding: false
      )

    signature =
      Base.url_encode64(:crypto.mac(:hmac, :sha256, secret, header <> "." <> payload),
        padding: false
      )

    Req.post!("http://127.0.0.1:#{port}/livekit/webhook",
      body: body,
      headers: [
        {"content-type", "application/webhook+json"},
        {"authorization", header <> "." <> payload <> "." <> signature}
      ],
      retry: false
    )
  end

  # Вошёл, получил токен, LiveKit подтвердил: `{клиент, сведения, имя участника, атрибуты}`.
  defp enter(client, ctx, channel, port) do
    client = join(client, ctx, channel)
    {client, server} = next_ephemeral(client, :voice_server_updated)
    token = claims(server.token)
    webhook(port, "participant_joined", token["video"]["room"], token["sub"], token["attributes"])
    {client, server, token}
  end

  defp voice_state(client, timeout \\ 2_000),
    do: next_ephemeral(client, :voice_state_updated, timeout)

  defp voice_left(client) do
    case voice_state(client) do
      {client, %{state: %{channel_id: 0}} = left} -> {client, left}
      {client, :timeout} -> flunk("нет ухода из голоса: #{inspect(client)}")
      {client, _other} -> voice_left(client)
    end
  end

  defp livekit_calls(method) do
    for {^method, body, _auth} <- Agent.get(:fake_livekit, & &1.calls), do: body
  end

  # Проход сверки целиком: LiveKit опрошен, процессы сообществ получили итог.
  defp reconcile(ctx) do
    Voice.reconcile_now()
    eventually(fn -> :sys.get_state(Voice).task == nil end)
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    state
  end

  defp eventually(fun, tries \\ 40) do
    case fun.() do
      result when result in [nil, false, []] and tries > 0 ->
        Process.sleep(25)
        eventually(fun, tries - 1)

      result ->
        result
    end
  end

  # --- Тесты ---

  test "вход: токен LiveKit по правам, видно после подтверждения, флаги и выход",
       %{port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    fox = join(fox, ctx, ctx.voice)
    {fox, server} = next_ephemeral(fox, :voice_server_updated)
    assert server.channel_id == ctx.voice and server.endpoint =~ "ws://127.0.0.1"
    token = claims(server.token)

    # Р128: имя комнаты с ключом инстанса, 5 минут, без канала данных; источники — по правам
    # @everyone (Р256): микрофон, камера, экран.
    assert token["sub"] == "user_#{ctx.user_id}_#{server.connection_id}"
    assert token["video"]["room"] == Voice.room({:guild, ctx.guild_id}, ctx.voice)
    assert token["exp"] - token["nbf"] == 360
    assert token["video"]["canPublishData"] == false
    assert token["video"]["canUpdateOwnMetadata"] == false

    assert Enum.sort(token["video"]["canPublishSources"]) ==
             ~w(camera microphone screen_share screen_share_audio)

    assert is_binary(token["attributes"]["kitsulan_proof"])

    # До подтверждения LiveKit — никому не видно.
    assert {owner, :timeout} = voice_state(owner, 300)

    assert webhook(
             port,
             "participant_joined",
             token["video"]["room"],
             token["sub"],
             token["attributes"]
           ).status ==
             200

    {owner, seen} = voice_state(owner)
    assert {seen.state.user_id, seen.state.channel_id} == {ctx.user_id, ctx.voice}
    assert seen.state.user.username == "fox" and seen.state.member.user_id == ctx.user_id
    {fox, own} = voice_state(fox)
    assert own.state.connection_id == server.connection_id

    # Флаги — тем же кадром с тем же соединением.
    fox = join(fox, ctx, ctx.voice, server.connection_id, self_mute: true, self_video: true)
    {owner, flags} = voice_state(owner)
    assert flags.state.self_mute and flags.state.self_video

    # Новая сессия видит голос в снимке.
    {_late, synced, _} = sync(port, ctx.owner)
    [guild] = Enum.filter(synced.guilds, &(&1.guild_id == ctx.guild_id))
    assert [%{user_id: user_id, self_mute: true}] = guild.voice_states
    assert user_id == ctx.user_id

    # Выход: всем — канал 0, LiveKit — участника прочь.
    _fox = join(fox, ctx, 0, server.connection_id)
    {_owner, left} = voice_state(owner)
    assert left.state.channel_id == 0 and left.state.connection_id == server.connection_id

    assert eventually(fn -> livekit_calls("RemoveParticipant") end) == [
             %{"room" => token["video"]["room"], "identity" => token["sub"]}
           ]

    # Вернуться с тем же именем (продлённый LiveKit токен) — нельзя: подключение закончило ядро.
    webhook(port, "participant_joined", token["video"]["room"], token["sub"], token["attributes"])
    assert eventually(fn -> length(livekit_calls("RemoveParticipant")) == 2 end)
  end

  test "отказы: голос не настроен, нет права, канал полон; модератор входит в полный",
       %{conn: conn, port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    # Текстовый канал — не голосовой.
    fox = join(fox, ctx, ctx.public)
    {fox, rejected} = next_ephemeral(fox, :voice_rejected)
    assert rejected.reason == :VOICE_REJECT_REASON_PERMISSION_DENIED

    # Канал на одного: владелец вошёл — лисе места нет, у владельца `move_members` — ему можно.
    {owner, _, _} = enter(owner, ctx, ctx.small, port)
    fox = join(fox, ctx, ctx.small)
    {fox, rejected} = next_ephemeral(fox, :voice_rejected)
    assert rejected.reason == :VOICE_REJECT_REASON_CHANNEL_FULL

    # Нет `connect` в канале.
    deny = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.voice,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        deny: Permissions.mask([:connect])
      }
    }

    {:ok, _} = call(conn, @guilds, "SetPermissionOverwrite", deny, token: ctx.owner)
    fox = join(fox, ctx, ctx.voice)
    {fox, rejected} = next_ephemeral(fox, :voice_rejected)
    assert rejected.reason == :VOICE_REJECT_REASON_PERMISSION_DENIED

    # Голос не настроен.
    Application.put_env(
      :kitsulan,
      :voice,
      Keyword.delete(Application.get_env(:kitsulan, :voice), :url)
    )

    _owner = join(owner, ctx, ctx.voice)
    _fox = join(fox, ctx, ctx.small)
    {_fox, rejected} = next_ephemeral(fox, :voice_rejected)
    assert rejected.reason == :VOICE_REJECT_REASON_UNAVAILABLE
  end

  test "модерация: заглушить снимает микрофон, право говорить — suppress, перенос, отключение",
       %{conn: conn, port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)
    {fox, server, token} = enter(fox, ctx, ctx.voice, port)
    {owner, _} = voice_state(owner)

    # Заглушить во всём сообществе (Р256): флаг виден всем, микрофон у LiveKit снят.
    mute = %G.UpdateMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id, voice_mute: true}
    {:ok, %{member: member}} = call(conn, @guilds, "UpdateMember", mute, token: ctx.owner)
    assert member.voice_mute
    {owner, muted} = voice_state(owner)
    assert muted.state.mute

    [update] = eventually(fn -> livekit_calls("UpdateParticipant") end)
    assert update["identity"] == token["sub"]

    assert update["permission"]["canSubscribe"] and
             update["permission"]["canPublishData"] == false

    refute "MICROPHONE" in update["permission"]["canPublishSources"]
    assert "CAMERA" in update["permission"]["canPublishSources"]

    # Лиса не может заглушить владельца.
    mute_owner = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.owner_id,
      voice_mute: true
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "UpdateMember", mute_owner, token: ctx.user)

    # Нет права говорить в канале — suppress.
    deny = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.voice,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        deny: Permissions.mask([:speak])
      }
    }

    {:ok, _} = call(conn, @guilds, "SetPermissionOverwrite", deny, token: ctx.owner)
    {owner, suppressed} = voice_state(owner)
    assert suppressed.state.suppress

    # Перенос: лисе — новый токен в другую комнату, остальным — новый канал.
    move = %G.MoveVoiceMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      channel_id: ctx.small
    }

    {:ok, _} = call(conn, @guilds, "MoveVoiceMember", move, token: ctx.owner)
    {fox, moved} = next_ephemeral(fox, :voice_server_updated)
    assert moved.channel_id == ctx.small and moved.connection_id == server.connection_id
    assert claims(moved.token)["video"]["room"] == Voice.room({:guild, ctx.guild_id}, ctx.small)
    {owner, relocated} = voice_state(owner)
    assert relocated.state.channel_id == ctx.small

    # Лиса не может переносить; владелец не в голосе — переносить некого.
    {:ok, _} =
      call(conn, @guilds, "UpdateMember", %{mute | voice_mute: false}, token: ctx.owner)

    {owner, _unmuted} = voice_state(owner)

    move_owner = %G.MoveVoiceMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      channel_id: 0
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "MoveVoiceMember", move_owner, token: ctx.user)

    kick = %G.MoveVoiceMemberRequest{guild_id: ctx.guild_id, user_id: ctx.owner_id, channel_id: 0}

    assert {:error, "not_found", _, _} =
             call(conn, @guilds, "MoveVoiceMember", kick, token: ctx.owner)

    # Отключить.
    disconnect = %G.MoveVoiceMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      channel_id: 0
    }

    {:ok, _} = call(conn, @guilds, "MoveVoiceMember", disconnect, token: ctx.owner)
    {_owner, left} = voice_state(owner)
    assert left.state.channel_id == 0

    # Своё лиса видит тоже — последним после заглушения, suppress и переноса.
    {_fox, own} = voice_left(fox)
    assert own.state.connection_id == server.connection_id
  end

  test "одно подключение на человека: новый вход выбивает прежний", %{port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {fox2, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    {_fox, first, _} = enter(fox, ctx, ctx.voice, port)
    {owner, _} = voice_state(owner)

    {_fox2, second, _} = enter(fox2, ctx, ctx.small, port)
    {owner, gone} = voice_state(owner)
    assert gone.state.connection_id == first.connection_id and gone.state.channel_id == 0
    {_owner, came} = voice_state(owner)
    assert came.state.connection_id == second.connection_id and came.state.channel_id == ctx.small
  end

  test "сверка: после перезапуска ядра звонок восстанавливается, пропавший снимается на втором проходе",
       %{port: port} = ctx do
    {owner, _, _} = sync(port, ctx.owner)
    room = Voice.room({:guild, ctx.guild_id}, ctx.voice)
    identity = Voice.identity(ctx.user_id, 4242)

    # В комнате LiveKit — участник с подписью ядра, которого ядро не помнит (перезапуск).
    participant = %{
      "identity" => identity,
      "attributes" => Voice.attributes(room, identity),
      "tracks" => [%{"source" => "MICROPHONE", "muted" => false}]
    }

    Agent.update(:fake_livekit, &%{&1 | rooms: %{room => [participant]}})

    reconcile(ctx)
    assert {owner, :timeout} = voice_state(owner, 300)
    reconcile(ctx)
    {owner, adopted} = voice_state(owner)
    assert {adopted.state.connection_id, adopted.state.self_mute} == {4242, false}
    # Принятому — сразу текущие права.
    assert [%{"identity" => ^identity}] = eventually(fn -> livekit_calls("UpdateParticipant") end)

    # Чужой участник без подписи — прочь на втором проходе.
    stranger = %{"identity" => Voice.identity(ctx.owner_id, 7), "attributes" => %{}}
    Agent.update(:fake_livekit, &%{&1 | rooms: %{room => [participant, stranger]}})
    reconcile(ctx)
    reconcile(ctx)

    assert eventually(fn -> livekit_calls("RemoveParticipant") end) |> Enum.map(& &1["identity"]) ==
             [stranger["identity"]]

    # Участник пропал из комнаты: первый проход — ещё в голосе, второй — снят.
    Agent.update(:fake_livekit, &%{&1 | rooms: %{room => []}})
    reconcile(ctx)
    assert {owner, :timeout} = voice_state(owner, 300)
    reconcile(ctx)
    {_owner, left} = voice_state(owner)
    assert left.state.connection_id == 4242 and left.state.channel_id == 0
  end

  test "настройки голосового канала: предел и битрейт, медленный режим «выключен» проходит",
       %{conn: conn} = ctx do
    update = fn fields ->
      request =
        struct(%G.UpdateChannelRequest{guild_id: ctx.guild_id, channel_id: ctx.voice}, fields)

      call(conn, @guilds, "UpdateChannel", request, token: ctx.owner)
    end

    # Клиент Fluxer шлёт с голосовым каналом и `rate_limit_per_user: 0`.
    {:ok, %{channel: channel}} = update.(user_limit: 2, bitrate: 32_000, slowmode_ms: 0)
    assert {channel.user_limit, channel.bitrate} == {2, 32_000}

    assert {:error, "invalid_argument", _, _} = update.(slowmode_ms: 1_000)
    assert {:error, "invalid_argument", _, _} = update.(bitrate: 1_000_000)
    assert {:error, "invalid_argument", _, _} = update.(user_limit: 100)

    # У текстового канала предела и битрейта нет.
    text = %G.UpdateChannelRequest{guild_id: ctx.guild_id, channel_id: ctx.public, user_limit: 2}

    assert {:error, "invalid_argument", _, _} =
             call(conn, @guilds, "UpdateChannel", text, token: ctx.owner)
  end

  test "вебхук с чужой подписью — 401", %{port: port} = ctx do
    response =
      Req.post!("http://127.0.0.1:#{port}/livekit/webhook",
        body: ~s({"event":"participant_joined"}),
        headers: [{"authorization", "a.b.c"}],
        retry: false
      )

    assert response.status == 401
    assert LiveKit.verify_webhook("{}", nil) == :error
    _ = ctx
  end
end
