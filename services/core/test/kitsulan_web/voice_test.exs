defmodule KitsulanWeb.VoiceTest do
  @moduledoc "Ш7а: голос — вход и токен LiveKit, подтверждение вебхуком, флаги, модерация, сверка."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers, VoiceHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.Voice
  alias Kitsulan.Voice.LiveKit
  alias Kitsulan.Voice.V1, as: VoiceV1

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :fake_livekit, :voice_channel]

  test "при одновременном запуске последнее место занимает один эфир, после выхода процесса оно свободно" do
    alias Kitsulan.Guilds.BroadcastLimits
    {:ok, 1} = Kitsulan.Admin.set_setting(:cli, "max_broadcasts", "1")
    parent = self()

    tasks =
      for id <- 1..3 do
        Task.async(fn ->
          send(parent, {:admitted, BroadcastLimits.reserve(-id)})

          receive do
            :done -> :ok
          end
        end)
      end

    admitted =
      for _ <- tasks do
        assert_receive {:admitted, answer}, 5000
        answer
      end

    assert Enum.count(admitted, & &1) == 1

    for task <- tasks do
      send(task.pid, :done)
      Task.await(task)
    end

    for _ <- 1..100, Registry.count(Kitsulan.BroadcastRegistry) > 0, do: Process.sleep(5)
    assert BroadcastLimits.reserve(-4)
    BroadcastLimits.release(-4)
  end

  test "место ведущего сохраняется при переподключении, предел зрителей меняется на ходу" do
    alias Kitsulan.Guilds.BroadcastLimits
    {:ok, 1} = Kitsulan.Admin.set_setting(:cli, "max_broadcast_viewers", "1")

    state = %{
      voice: %{stages: %{}, by_id: %{1 => %{channel_id: 7, user_id: 2, confirmed: false}}}
    }

    admits = fn state, user -> BroadcastLimits.admits?(state, 7, user, &(&1 == 1)) end
    refute admits.(state, 3)
    assert admits.(state, 1)
    live = put_in(state.voice.stages[7], %{host: 1})
    assert admits.(live, 1)
    assert admits.(live, 2)
    refute admits.(live, 3)
    {:ok, 2} = Kitsulan.Admin.set_setting(:cli, "max_broadcast_viewers", "2")
    assert admits.(live, 3)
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

  test "Р422: один ведущий, отдельный чат, временная модерация и запрет до конца эфира", ctx do
    {:ok, %{channel: channel}} =
      call(
        ctx.conn,
        @guilds,
        "CreateChannel",
        %G.CreateChannelRequest{
          guild_id: ctx.guild_id,
          kind: :CHANNEL_KIND_BROADCAST,
          name: "эфир"
        },
        token: ctx.owner
      )

    id = channel.channel_id

    act = fn token, action, attrs ->
      req =
        struct!(
          %VoiceV1.BroadcastRequest{guild_id: ctx.guild_id, channel_id: id, action: action},
          attrs
        )

      call(ctx.conn, "kitsulan.voice.v1.VoiceService", "Broadcast", req, token: token)
    end

    {owner, _, _} = sync(ctx.port, ctx.owner)
    {owner, _, _} = enter(owner, ctx, id, ctx.port)
    {owner, _} = voice_state(owner)
    {fox, _, _} = sync(ctx.port, ctx.user)
    {fox, _, token} = enter(fox, ctx, id, ctx.port)
    refute token["video"]["canPublish"]
    refute token["video"]["canSubscribe"]
    {fox, _} = voice_state(fox)

    assert {:error, "permission_denied", _, _} =
             act.(ctx.user, :BROADCAST_ACTION_START, text: "Гость")

    {:ok, 1} = Kitsulan.Admin.set_setting(:cli, "max_broadcasts", "1")
    {:ok, 1} = Kitsulan.Admin.set_setting(:cli, "max_broadcast_viewers", "1")
    assert Kitsulan.Guilds.BroadcastLimits.reserve(-1)
    assert {:error, _, _, _} = act.(ctx.owner, :BROADCAST_ACTION_START, text: "Нет мест")
    Kitsulan.Guilds.BroadcastLimits.release(-1)
    {:ok, %{broadcast_id: live}} = act.(ctx.owner, :BROADCAST_ACTION_START, text: "Финал")
    assert live > 0
    refute Kitsulan.Guilds.BroadcastLimits.reserve(-1)
    assert {:error, _, _, _} = act.(ctx.owner, :BROADCAST_ACTION_START, text: "Другой")

    assert {:error, _, _, _} =
             call(
               ctx.conn,
               "kitsulan.voice.v1.VoiceService",
               "UpdateStage",
               %VoiceV1.UpdateStageRequest{
                 guild_id: ctx.guild_id,
                 channel_id: id,
                 action: :STAGE_ACTION_PROMOTE_SELF
               },
               token: ctx.owner
             )

    assert {:error, _, _, _} =
             act.(ctx.user, :BROADCAST_ACTION_POST, broadcast_id: live, text: "нет")

    {:ok, _} = act.(ctx.user, :BROADCAST_ACTION_JOIN_CHAT, broadcast_id: live)

    {:ok, %{lines: [line]}} =
      act.(ctx.user, :BROADCAST_ACTION_POST, broadcast_id: live, text: "Игры 🎮 @everyone")

    assert {:ok, %{lines: []}} = act.(ctx.owner, :BROADCAST_ACTION_VIEW, [])

    assert {:ok, %{messages: []}} =
             Kitsulan.Messages.history(ctx.guild_id, ctx.owner_id, id, nil, 10)

    assert {:ok, %{unchanged: true, lines: []}} =
             act.(ctx.user, :BROADCAST_ACTION_VIEW, broadcast_id: live, revision: line.id)

    assert {:error, _, _, _} =
             act.(ctx.user, :BROADCAST_ACTION_KEEP, broadcast_id: live, message_id: line.id)

    {:ok, _} =
      act.(ctx.owner, :BROADCAST_ACTION_APPOINT, broadcast_id: live, user_id: ctx.user_id)

    assert {:ok, %{moderator: true}} = act.(ctx.user, :BROADCAST_ACTION_VIEW, [])

    for _ <- 1..2 do
      assert {:ok, %{lines: [%{saved: true}]}} =
               act.(ctx.user, :BROADCAST_ACTION_KEEP, broadcast_id: live, message_id: line.id)
    end

    {:ok, _} =
      act.(ctx.owner, :BROADCAST_ACTION_DISMISS, broadcast_id: live, user_id: ctx.user_id)

    assert {:error, _, _, _} = act.(ctx.user, :BROADCAST_ACTION_END, broadcast_id: live)

    {:ok, %{messages: [saved]}} =
      Kitsulan.Messages.history(ctx.guild_id, ctx.owner_id, id, nil, 10)

    assert saved.content =~ "Игры 🎮"
    refute saved.mention_everyone
    {:ok, %{revision: old}} = act.(ctx.owner, :BROADCAST_ACTION_JOIN_CHAT, broadcast_id: live)

    {:ok, %{lines: [fresh], append_from_id: first}} =
      act.(ctx.owner, :BROADCAST_ACTION_POST,
        broadcast_id: live,
        revision: old,
        text: "Следующий раунд"
      )

    assert first == line.id and fresh.text == "Следующий раунд"

    assert {:ok, %{lines: [_, _], append_from_id: 0}} =
             act.(ctx.user, :BROADCAST_ACTION_VIEW, broadcast_id: live, revision: line.id)

    {:ok, _} =
      act.(ctx.owner, :BROADCAST_ACTION_EXCLUDE, broadcast_id: live, user_id: ctx.user_id)

    {fox, _} = voice_left(fox)
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    assert {:error, :permission_denied} = Kitsulan.Guilds.Voice.enter(state, ctx.user_id, id)
    assert {:error, _, _, _} = act.(ctx.user, :BROADCAST_ACTION_VIEW, [])
    {:ok, _} = act.(ctx.owner, :BROADCAST_ACTION_END, broadcast_id: live)
    {owner, _} = voice_left(owner)
    {owner, _, _} = enter(owner, ctx, id, ctx.port)
    {owner, _} = voice_state(owner)
    {:ok, %{broadcast_id: next}} = act.(ctx.owner, :BROADCAST_ACTION_START, text: "Новый")
    assert next != live
    {fox, _, _} = enter(fox, ctx, id, ctx.port)
    {fox, _} = voice_state(fox)

    assert {:ok, %{lines: [], moderator: false}} =
             act.(ctx.user, :BROADCAST_ACTION_JOIN_CHAT, broadcast_id: next)

    assert {:error, _, _, _} =
             act.(ctx.user, :BROADCAST_ACTION_POST, broadcast_id: live, text: "старый")

    {:ok, _} =
      act.(ctx.owner, :BROADCAST_ACTION_APPOINT, broadcast_id: next, user_id: ctx.user_id)

    owner |> join(ctx, 0) |> voice_left()
    {:ok, %{return_by_ms: due}} = act.(ctx.user, :BROADCAST_ACTION_VIEW, [])
    assert_in_delta due, System.system_time(:millisecond) + 300_000, 3000
    {:ok, _} = act.(ctx.user, :BROADCAST_ACTION_END, broadcast_id: next)
    voice_left(fox)
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    assert state.voice.stages == %{}
    assert eventually(fn -> length(livekit_calls("RemoveParticipant")) >= 4 end)
  end

  test "Р421: управление отдельным правом или тремя правами, завершение при опустении", ctx do
    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_STAGE,
      name: "турнир",
      user_limit: 10_000
    }

    {:ok, %{channel: channel}} =
      call(ctx.conn, @guilds, "CreateChannel", create, token: ctx.owner)

    id = channel.channel_id

    set = fn rights, deny ->
      req = %G.SetPermissionOverwriteRequest{
        guild_id: ctx.guild_id,
        channel_id: id,
        overwrite: %G.PermissionOverwrite{
          target: :OVERWRITE_TARGET_MEMBER,
          target_id: ctx.user_id,
          allow: Permissions.mask(rights),
          deny: Permissions.mask(deny)
        }
      }

      assert {:ok, _} = call(ctx.conn, @guilds, "SetPermissionOverwrite", req, token: ctx.owner)
    end

    act = fn action ->
      req = %VoiceV1.UpdateStageRequest{
        guild_id: ctx.guild_id,
        channel_id: id,
        action: action,
        topic: "Турнир"
      }

      call(ctx.conn, "kitsulan.voice.v1.VoiceService", "UpdateStage", req, token: ctx.user)
    end

    set.([:manage_stage], [])
    {fox, _, _} = sync(ctx.port, ctx.user)
    {fox, _, _} = enter(fox, ctx, id, ctx.port)
    {fox, _} = voice_state(fox)
    assert {:ok, %{stage_id: first}} = act.(:STAGE_ACTION_START)
    assert {:ok, _} = act.(:STAGE_ACTION_PROMOTE_SELF)
    set.([:mute_members, :move_members], [:request_to_speak])
    assert {:error, "permission_denied", _, _} = act.(:STAGE_ACTION_END)
    assert {:ok, _} = act.(:STAGE_ACTION_AUDIENCE)
    assert {:error, "permission_denied", _, _} = act.(:STAGE_ACTION_RAISE)
    set.([:manage_channels, :mute_members, :move_members], [])
    assert {:ok, _} = act.(:STAGE_ACTION_END)
    assert {:ok, %{stage_id: second}} = act.(:STAGE_ACTION_START)
    assert second != first
    assert eventually(fn -> length(livekit_calls("UpdateParticipant")) == 2 end)
    fox |> join(ctx, 0) |> voice_left()
    assert eventually(fn -> length(livekit_calls("RemoveParticipant")) == 1 end)
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    assert state.voice.stages == %{}
  end

  test "Р421: трибуна, приглашение не открывает микрофон до согласия", ctx do
    {:ok, %{channel: channel}} =
      call(
        ctx.conn,
        @guilds,
        "CreateChannel",
        %G.CreateChannelRequest{
          guild_id: ctx.guild_id,
          kind: :CHANNEL_KIND_STAGE,
          name: "сцена",
          bitrate: 64000
        },
        token: ctx.owner
      )

    id = channel.channel_id

    act = fn token, action, attrs ->
      req =
        struct!(
          %VoiceV1.UpdateStageRequest{guild_id: ctx.guild_id, channel_id: id, action: action},
          attrs
        )

      call(ctx.conn, "kitsulan.voice.v1.VoiceService", "UpdateStage", req, token: token)
    end

    {owner, _, _} = sync(ctx.port, ctx.owner)
    {owner, _, _} = enter(owner, ctx, id, ctx.port)
    {owner, %{state: %{suppress: true, stage_id: 0}}} = voice_state(owner)
    {:ok, %{stage_id: event}} = act.(ctx.owner, :STAGE_ACTION_START, topic: "Игры")
    assert event > 0
    {fox, _, _} = sync(ctx.port, ctx.user)
    {fox, _, token} = enter(fox, ctx, id, ctx.port)
    assert token["video"]["canPublish"] == false
    {fox, %{state: %{suppress: true, stage_id: ^event, stage_topic: "Игры"}}} = voice_state(fox)

    assert {:error, "permission_denied", _, _} =
             act.(ctx.user, :STAGE_ACTION_EDIT, topic: "Чужая")

    assert {:error, "permission_denied", _, _} = act.(ctx.user, :STAGE_ACTION_PROMOTE_SELF, [])
    assert {:ok, _} = act.(ctx.user, :STAGE_ACTION_RAISE, [])
    {fox, %{state: %{suppress: true, request_to_speak_ms: raised}}} = voice_state(fox)
    assert raised > 0
    assert {:error, "permission_denied", _, _} = act.(ctx.user, :STAGE_ACTION_ACCEPT, [])
    assert {:ok, _} = act.(ctx.owner, :STAGE_ACTION_INVITE, user_id: ctx.user_id)
    {fox, %{state: %{suppress: false, request_to_speak_ms: invited}}} = voice_state(fox)
    assert invited > 0
    assert [] == livekit_calls("UpdateParticipant")

    assert {:error, "permission_denied", _, _} =
             act.(ctx.owner, :STAGE_ACTION_ACCEPT, user_id: ctx.user_id)

    assert {:ok, _} = act.(ctx.user, :STAGE_ACTION_ACCEPT, [])
    {fox, %{state: %{suppress: false, request_to_speak_ms: 0}}} = voice_state(fox)
    [update] = eventually(fn -> livekit_calls("UpdateParticipant") end)
    assert "MICROPHONE" in update["permission"]["canPublishSources"]
    assert {:ok, _} = act.(ctx.owner, :STAGE_ACTION_AUDIENCE, user_id: ctx.user_id)
    {fox, %{state: %{suppress: true, stage_id: ^event}}} = voice_state(fox)

    assert eventually(fn ->
             Enum.any?(
               livekit_calls("UpdateParticipant"),
               &(&1["permission"]["canPublish"] == false)
             )
           end)

    # Уходит последний выступающий, мероприятие остаётся, при возвращении он слушатель.
    assert {:ok, _} = act.(ctx.owner, :STAGE_ACTION_INVITE, user_id: ctx.user_id)
    assert {:ok, _} = act.(ctx.user, :STAGE_ACTION_ACCEPT, [])
    fox |> join(ctx, 0) |> voice_left()
    {fox, _, token} = enter(fox, ctx, id, ctx.port)
    assert token["video"]["canPublish"] == false

    {fox, %{state: %{stage_id: ^event, suppress: true, request_to_speak_ms: 0}}} =
      voice_state(fox)

    assert {:error, "permission_denied", _, _} = act.(ctx.user, :STAGE_ACTION_ACCEPT, [])
    assert {:ok, _} = act.(ctx.owner, :STAGE_ACTION_EDIT, topic: "Новая")
    assert {:ok, _} = act.(ctx.owner, :STAGE_ACTION_END, disconnect_all: true)
    voice_left(fox)
    voice_left(owner)
    assert eventually(fn -> length(livekit_calls("RemoveParticipant")) == 3 end)
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    assert state.voice.stages == %{}
  end

  test "звук входа только у слушателей комнаты после подтверждения, без дублей", ctx do
    {:ok, sound} = Voice.EntranceSounds.upload(ctx.user_id, "intro", entrance_wav(120))
    {:ok, _} = Voice.EntranceSounds.choose(ctx.user_id, "guilds", sound.id)
    {owner, _, _} = sync(ctx.port, ctx.owner)
    {owner, _, _} = enter(owner, ctx, ctx.voice, ctx.port)
    {other, _, _} = sync(ctx.port, ctx.owner)
    {other, _, _} = enter(other, ctx, ctx.small, ctx.port)
    {fox, _, _} = sync(ctx.port, ctx.user)
    fox = join(fox, ctx, ctx.voice)
    {fox, server} = next_ephemeral(fox, :voice_server_updated)
    {owner, :timeout} = next_ephemeral(owner, :entrance_sound_play, 120)
    token = claims(server.token)

    confirm = fn ->
      webhook(
        ctx.port,
        "participant_joined",
        token["video"]["room"],
        token["sub"],
        token["attributes"]
      )
    end

    confirm.()
    {owner, event} = next_ephemeral(owner, :entrance_sound_play)

    assert event.sound_id == sound.id and event.user_id == ctx.user_id and
             event.channel_id == ctx.voice

    assert {:ok, bytes} = Voice.EntranceSounds.audio(ctx.owner_id, sound.id, event.ticket)
    assert bytes == entrance_wav(120)
    {_, own} = next_ephemeral(fox, :entrance_sound_play)
    assert own.ticket != event.ticket
    assert {_, :timeout} = next_ephemeral(other, :entrance_sound_play, 150)

    # Повторный вебхук подавляется даже после окончания интервала.
    import Ecto.Query, only: [from: 2]

    Kitsulan.Repo.delete_all(
      from p in "entrance_plays", where: p.user_id == ^ctx.user_id and p.channel_id == ^ctx.voice
    )

    confirm.()
    assert {_, :timeout} = next_ephemeral(owner, :entrance_sound_play, 250)
  end

  test "запрет звука на канале не запрещает микрофон", ctx do
    {:ok, sound} = Voice.EntranceSounds.upload(ctx.user_id, "intro", entrance_wav(120))
    {:ok, _} = Voice.EntranceSounds.choose(ctx.user_id, "global", sound.id)

    deny = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.voice,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        deny: Permissions.mask([:use_entrance_sounds])
      }
    }

    {:ok, _} = call(ctx.conn, @guilds, "SetPermissionOverwrite", deny, token: ctx.owner)
    {fox, _, _} = sync(ctx.port, ctx.user)
    {fox, _, token} = enter(fox, ctx, ctx.voice, ctx.port)
    assert "microphone" in token["video"]["canPublishSources"]
    {fox, _} = voice_state(fox)
    assert {_, :timeout} = next_ephemeral(fox, :entrance_sound_play, 250)
  end

  test "дружба не открывает скрытый голосовой канал в событиях и снимке", ctx do
    alias Kitsulan.Relationships.Friends
    assert :ok = Friends.change(ctx.owner_id, {:user_id, ctx.user_id}, {:request, true})
    assert :ok = Friends.change(ctx.user_id, {:user_id, ctx.owner_id}, {:accept, true})
    assert Friends.get(ctx.user_id, ctx.owner_id).friend_shares_voice_activity

    deny = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.voice,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        deny: Permissions.mask([:view_channel])
      }
    }

    {:ok, _} = call(ctx.conn, @guilds, "SetPermissionOverwrite", deny, token: ctx.owner)
    {viewer, _, _} = sync(ctx.port, ctx.user)
    {owner, _, _} = sync(ctx.port, ctx.owner)
    {owner, _, _} = enter(owner, ctx, ctx.voice, ctx.port)
    assert {_, %{state: %{channel_id: id}}} = voice_state(owner)
    assert id == ctx.voice
    assert {_, :timeout} = voice_state(viewer, 300)
    {_, snapshot, _} = sync(ctx.port, ctx.user)
    guild = Enum.find(snapshot.guilds, &(&1.guild_id == ctx.guild_id))
    assert guild.voice_states == []
  end

  test "вход: токен LiveKit по правам, видно после подтверждения, флаги и выход",
       %{port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    fox = join(fox, ctx, ctx.voice)
    {fox, server} = next_ephemeral(fox, :voice_server_updated)
    assert server.channel_id == ctx.voice and server.endpoint =~ "ws://127.0.0.1"
    token = claims(server.token)

    # Р128: имя комнаты с ключом инстанса, минута (Р339) и минута запаса на часы; канал данных открыт
    # (Р322); источники — по правам @everyone (Р256): микрофон, камера, экран.
    assert token["sub"] == "user_#{ctx.user_id}_#{server.connection_id}"
    assert token["video"]["room"] == Voice.room({:guild, ctx.guild_id}, ctx.voice)
    assert token["exp"] - token["nbf"] == 120
    assert token["video"]["canPublishData"] == true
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

  test "кто что смотрит: только показы того же канала, без своего и повторов (Ш7г)",
       %{port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    {owner, owner_server, _} = enter(owner, ctx, ctx.voice, port)
    {fox, fox_server, _} = enter(fox, ctx, ctx.voice, port)
    {owner, _} = voice_state(owner)
    {owner, _} = voice_state(owner)

    # Лиса смотрит показ хозяина; свой, чужой и повтор ядро отбрасывает.
    stranger = 4242

    fox =
      join(fox, ctx, ctx.voice, fox_server.connection_id,
        self_mute: true,
        watching: [
          owner_server.connection_id,
          fox_server.connection_id,
          stranger,
          owner_server.connection_id
        ]
      )

    {owner, seen} = voice_state(owner)
    assert seen.state.user_id == ctx.user_id
    assert seen.state.watching == [owner_server.connection_id]

    # Пустой список — снят.
    _fox = join(fox, ctx, ctx.voice, fox_server.connection_id, self_mute: true, watching: [])
    {_owner, seen} = voice_state(owner)
    assert seen.state.user_id == ctx.user_id and seen.state.watching == []
  end

  test "сняли право на камеру или показ экрана — флаг гаснет у всех (Ш7г)",
       %{conn: conn, port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    {fox, server, _} = enter(fox, ctx, ctx.voice, port)
    {owner, _} = voice_state(owner)
    _fox = join(fox, ctx, ctx.voice, server.connection_id, self_video: true, self_stream: true)
    {owner, on} = voice_state(owner)
    assert on.state.self_video and on.state.self_stream

    deny = fn rights ->
      %G.SetPermissionOverwriteRequest{
        guild_id: ctx.guild_id,
        channel_id: ctx.voice,
        overwrite: %G.PermissionOverwrite{
          target: :OVERWRITE_TARGET_ROLE,
          target_id: ctx.guild_id,
          deny: Permissions.mask(rights)
        }
      }
    end

    {:ok, _} = call(conn, @guilds, "SetPermissionOverwrite", deny.([:video]), token: ctx.owner)
    {owner, off} = voice_state(owner)
    assert {off.state.self_video, off.state.self_stream} == {false, true}

    {:ok, _} =
      call(conn, @guilds, "SetPermissionOverwrite", deny.([:video, :stream]), token: ctx.owner)

    {_owner, off} = voice_state(owner)
    assert {off.state.self_video, off.state.self_stream} == {false, false}
  end

  test "видео сверх потолка инстанса — участника прочь из комнаты (Р339)", %{port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {_fox, _server, token} = enter(fox, ctx, ctx.voice, port)
    room = token["video"]["room"]

    publish = fn track ->
      webhook(port, "track_published", room, token["sub"], token["attributes"], %{
        "track" => track
      })
    end

    video = &%{"sid" => "TR_v", "type" => "VIDEO", "source" => &1, "width" => &2, "height" => &3}

    # Потолки по умолчанию — экран 1080p, камера 720p (Р323); сравнивается площадь кадра, пропорции
    # любые: экран 16:9, узкое окно, камера 4:3 и повёрнутая. Звук размеров не несёт.
    publish.(video.("SCREEN_SHARE", 1920, 1080))
    publish.(video.("SCREEN_SHARE", 900, 2000))
    publish.(video.("CAMERA", 960, 720))
    publish.(video.("CAMERA", 720, 1280))
    publish.(%{"sid" => "TR_a", "type" => "AUDIO", "source" => "MICROPHONE"})

    assert Voice.video_allowed?(:screen_share, 2000, 1125)
    refute Voice.video_allowed?(:screen_share, 2560, 1440)

    # Камера 1080p при потолке 720p — прочь, остальное не тронуто.
    publish.(video.("CAMERA", 1920, 1080))

    assert eventually(fn -> livekit_calls("RemoveParticipant") end) == [
             %{"room" => room, "identity" => token["sub"]}
           ]

    Process.sleep(50)
    assert length(livekit_calls("RemoveParticipant")) == 1
  end

  test "Р420: превью до входа требует права подключаться", %{conn: conn, port: port} = ctx do
    {owner, _, _} = sync(port, ctx.owner)
    {owner, server, _} = enter(owner, ctx, ctx.voice, port)
    owner = join(owner, ctx, ctx.voice, server.connection_id, self_stream: true)
    {_, _} = voice_state(owner)

    ref = %VoiceV1.StreamRef{
      guild_id: ctx.guild_id,
      channel_id: ctx.voice,
      connection_id: server.connection_id
    }

    service = "kitsulan.voice.v1.VoiceService"
    put = %VoiceV1.PutStreamPreviewRequest{stream: ref, image: <<255, 216, 255, 1>>}
    get = %VoiceV1.GetStreamPreviewRequest{stream: ref}
    assert {:ok, _} = call(conn, service, "PutStreamPreview", put, token: ctx.owner)
    assert {:ok, _} = call(conn, service, "GetStreamPreview", get, token: ctx.user)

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

    assert {:error, "not_found", _, _} =
             call(conn, service, "GetStreamPreview", get, token: ctx.user)
  end

  test "превью показа экрана: заливает показывающий, видит канал — смотрит; показ кончился — нет (Ш7г)",
       %{conn: conn, port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)
    {fox, server, _} = enter(fox, ctx, ctx.voice, port)
    {_owner, _} = voice_state(owner)

    service = "kitsulan.voice.v1.VoiceService"

    stream = %VoiceV1.StreamRef{
      guild_id: ctx.guild_id,
      channel_id: ctx.voice,
      connection_id: server.connection_id
    }

    put = fn token, image ->
      call(
        conn,
        service,
        "PutStreamPreview",
        %VoiceV1.PutStreamPreviewRequest{stream: stream, image: image},
        token: token
      )
    end

    get = fn token ->
      call(conn, service, "GetStreamPreview", %VoiceV1.GetStreamPreviewRequest{stream: stream},
        token: token
      )
    end

    jpeg = <<0xFF, 0xD8, 0xFF, 0xE0>> <> :binary.copy(<<1>>, 100)

    # Экран не показывается — превью не принять.
    assert {:error, "not_found", _, _} = put.(ctx.user, jpeg)

    fox = join(fox, ctx, ctx.voice, server.connection_id, self_stream: true)
    {fox, _} = voice_state(fox)

    # Чужой показ не залить; не JPEG — отказ у поля.
    assert {:error, "not_found", _, _} = put.(ctx.owner, jpeg)

    assert {:error, "invalid_argument", %{field_violations: [%{field: "image"}]}, _} =
             put.(ctx.user, "png?")

    assert {:ok, _} = put.(ctx.user, jpeg)

    assert {:ok, %{image: ^jpeg, updated_at_ms: at}} = get.(ctx.owner)
    assert at > 0

    {:ok, pid} = Kitsulan.Guilds.Server.running_local(ctx.guild_id)

    :sys.replace_state(pid, fn state ->
      update_in(state.voice.previews[server.connection_id].updated_at_ms, &(&1 - 46_000))
    end)

    assert {:error, "not_found", _, _} = get.(ctx.owner)
    assert {:ok, _} = put.(ctx.user, jpeg)

    other = %{stream | channel_id: ctx.small}

    assert {:error, "not_found", _, _} =
             call(
               conn,
               service,
               "GetStreamPreview",
               %VoiceV1.GetStreamPreviewRequest{stream: other},
               token: ctx.owner
             )

    assert {:error, "not_found", _, _} =
             call(
               conn,
               service,
               "PutStreamPreview",
               %VoiceV1.PutStreamPreviewRequest{stream: other, image: jpeg},
               token: ctx.user
             )

    assert {:error, "not_found", _, _} =
             call(
               conn,
               service,
               "PutStreamPreview",
               %VoiceV1.PutStreamPreviewRequest{stream: stream, clear: true},
               token: ctx.owner
             )

    assert {:ok, _} =
             call(
               conn,
               service,
               "PutStreamPreview",
               %VoiceV1.PutStreamPreviewRequest{stream: stream, clear: true},
               token: ctx.user
             )

    assert {:error, "not_found", _, _} = get.(ctx.owner)
    assert {:ok, _} = put.(ctx.user, jpeg)

    # Показ кончился — превью ушло.
    _fox = join(fox, ctx, ctx.voice, server.connection_id, self_stream: false)
    assert eventually(fn -> match?({:error, "not_found", _, _}, get.(ctx.owner)) end)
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

    # Заглушённый не говорит, но канал данных у него остаётся: зрителю он тоже нужен (Р322).
    assert update["permission"]["canSubscribe"] and
             update["permission"]["canPublishData"] == true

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

  test "несколько подключений человека (Р369): новое не выбивает прежнее, выход — и с другого устройства",
       %{port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    {fox2, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    {_fox, first, _} = enter(fox, ctx, ctx.voice, port)
    {owner, _} = voice_state(owner)

    # Второе устройство — в другой канал: прежнее подключение остаётся.
    {fox2, second, _} = enter(fox2, ctx, ctx.small, port)
    {owner, came} = voice_state(owner)
    assert came.state.connection_id == second.connection_id and came.state.channel_id == ctx.small
    assert {owner, :timeout} = voice_state(owner, 300)

    assert Enum.sort(Voice.claims(ctx.user_id)) ==
             Enum.sort([
               {{:guild, ctx.guild_id}, first.connection_id},
               {{:guild, ctx.guild_id}, second.connection_id}
             ])

    # Предел людей в канале — люди, а не подключения: в «на двоих» (предел 1) лиса входит и третьим
    # устройством.
    {fox3, _, _} = sync(port, ctx.user)
    {_fox3, third, _} = enter(fox3, ctx, ctx.small, port)
    {owner, %{state: %{connection_id: third_id}}} = voice_state(owner)
    assert third_id == third.connection_id

    # Второе устройство отключает первое — по номеру подключения.
    _fox2 = join(fox2, ctx, 0, first.connection_id)
    {_owner, gone} = voice_left(owner)
    assert gone.state.connection_id == first.connection_id
    assert length(Voice.claims(ctx.user_id)) == 2
  end

  test "предел подключений одного человека в канале (Р369): по умолчанию 5, у канала — свой",
       %{conn: conn, port: port} = ctx do
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    assert state.channels[ctx.voice].voice_connection_limit == 5

    update = %G.UpdateChannelRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.voice,
      voice_connection_limit: 1
    }

    assert {:ok, %{channel: %{voice_connection_limit: 1}}} =
             call(conn, @guilds, "UpdateChannel", update, token: ctx.owner)

    for limit <- [0, 101] do
      assert {:error, "invalid_argument", _, _} =
               call(conn, @guilds, "UpdateChannel", %{update | voice_connection_limit: limit},
                 token: ctx.owner
               )
    end

    {fox, _, _} = sync(port, ctx.user)
    {fox2, _, _} = sync(port, ctx.user)
    {_fox, _first, _} = enter(fox, ctx, ctx.voice, port)

    fox2 = join(fox2, ctx, ctx.voice)

    assert {_fox2, %{reason: :VOICE_REJECT_REASON_CONNECTION_LIMIT}} =
             next_ephemeral(fox2, :voice_rejected)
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

  test "настройки голосового канала: предел, битрейт и медленный режим чата (Р353)",
       %{conn: conn} = ctx do
    update = fn fields ->
      request =
        struct(%G.UpdateChannelRequest{guild_id: ctx.guild_id, channel_id: ctx.voice}, fields)

      call(conn, @guilds, "UpdateChannel", request, token: ctx.owner)
    end

    # Клиент Fluxer шлёт с голосовым каналом и `rate_limit_per_user: 0`.
    {:ok, %{channel: channel}} = update.(user_limit: 2, bitrate: 32_000, slowmode_ms: 0)
    assert {channel.user_limit, channel.bitrate} == {2, 32_000}

    assert {:ok, %{channel: %{slowmode_ms: 1_000}}} = update.(slowmode_ms: 1_000)
    assert {:error, "invalid_argument", _, _} = update.(bitrate: 1_000_000)
    assert {:error, "invalid_argument", _, _} = update.(user_limit: 100)

    # У текстового канала предела и битрейта нет.
    text = %G.UpdateChannelRequest{guild_id: ctx.guild_id, channel_id: ctx.public, user_limit: 2}

    assert {:error, "invalid_argument", _, _} =
             call(conn, @guilds, "UpdateChannel", text, token: ctx.owner)
  end

  test "без соединения: ушедший из голоса после Resumed приходит уходом", %{port: port} = ctx do
    {fox, ready, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    {owner, server, _} = enter(owner, ctx, ctx.voice, port)
    {_fox, seen} = voice_state(fox)
    assert {seen.state.user_id, seen.state.channel_id} == {ctx.owner_id, ctx.voice}

    # Лиса без связи — хозяин вышел.
    KitsulanWeb.GatewayClient.close(fox)
    Process.sleep(100)
    owner = join(owner, ctx, 0, server.connection_id)
    {_owner, _} = voice_left(owner)

    fox = KitsulanWeb.GatewayClient.connect(port)
    {fox, %GW.ServerFrame{kind: {:hello, _}}} = KitsulanWeb.GatewayClient.recv(fox)
    resume = %GW.Resume{token: ctx.user, session_id: ready.session_id, last_seq: 0}
    fox = KitsulanWeb.GatewayClient.send_frame(fox, %GW.ClientFrame{kind: {:resume, resume}})

    {_fox, left} = voice_left(fox)
    assert {left.state.user_id, left.state.connection_id} == {ctx.owner_id, server.connection_id}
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
