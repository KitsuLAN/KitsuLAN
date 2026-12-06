defmodule KitsulanWeb.VoiceE2ETest do
  @moduledoc """
  Ш7д: журнал зашифрованного звонка (Р324–Р327) насквозь — вход с блоком до токена, рассылки
  сверки и совпавшие эмодзи у участников, отказы ядра (без блока, устаревший, чужое имя, уборка
  того, кто в звонке), уборка ушедшего, флаг канала и конец звонка при его смене, запись только с
  устройства, которое в звонке (Р368).

  Участники — клиентская сторона того же крейта (`Kitsulan.Voice.E2E.Native.client_*`).
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers, VoiceHelpers}

  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Voice.E2E.Native
  alias Kitsulan.Voice.V1, as: VoiceV1

  @voice "kitsulan.voice.v1.VoiceService"
  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :fake_livekit]

  # --- Помощники ---

  defp join(client, guild_id, channel_id, block) do
    frame = %GW.UpdateVoiceState{guild_id: guild_id, channel_id: channel_id, e2e_block: block}
    send_kind(client, :update_voice_state, frame)
  end

  defp leave(client, guild_id, connection_id) do
    frame = %GW.UpdateVoiceState{guild_id: guild_id, channel_id: 0, connection_id: connection_id}
    send_kind(client, :update_voice_state, frame)
  end

  # Вошёл с блоком, LiveKit подтвердил; участник начал звонок со своего блока.
  defp enter(client, port, guild_id, channel_id, e2e, block) do
    client = join(client, guild_id, channel_id, block)
    {client, server} = next_ephemeral(client, :voice_server_updated)
    assert server.e2ee
    token = claims(server.token)
    webhook(port, "participant_joined", token["video"]["room"], token["sub"], token["attributes"])
    {:ok, own} = Native.client_to_server(block)
    :ok = Native.client_start(e2e, own)
    {client, server}
  end

  defp call_ref(guild_id, channel_id),
    do: %VoiceV1.CallRef{guild_id: guild_id, channel_id: channel_id}

  # `connection_id` — голосовое подключение устройства (Р368); 0 — клиент до Р368.
  defp apply_block(conn, token, connection_id, guild_id, channel_id, block) do
    request = %VoiceV1.ApplyCallBlockRequest{
      call: call_ref(guild_id, channel_id),
      block: block,
      connection_id: connection_id
    }

    call(conn, @voice, "ApplyCallBlock", request, token: token)
  end

  defp send_broadcast(conn, token, connection_id, guild_id, channel_id, message) do
    request = %VoiceV1.SendCallBroadcastRequest{
      call: call_ref(guild_id, channel_id),
      broadcast: message,
      connection_id: connection_id
    }

    call(conn, @voice, "SendCallBroadcast", request, token: token)
  end

  # Следующее `CallChainUpdated`, подходящее под `check`.
  defp chain_until(client, check) do
    case next_ephemeral(client, :call_chain_updated) do
      {_client, :timeout} ->
        flunk("нет нужного CallChainUpdated")

      {client, update} ->
        if check.(update), do: {client, update}, else: chain_until(client, check)
    end
  end

  # Свои рассылки сверки — ядру; что ядро раздало — участникам. До эмодзи нужно два круга:
  # обязательства, затем раскрытия. Участник — `{токен, клиент журнала, сессия, подключение}`.
  defp verify(conn, guild_id, channel_id, members) do
    Enum.reduce(1..2, members, fn _round, members ->
      sent =
        for {token, e2e, _client, connection_id} <- members,
            {:ok, messages} = Native.client_outbound(e2e),
            message <- messages do
          {:ok, _} = send_broadcast(conn, token, connection_id, guild_id, channel_id, message)
        end

      Enum.map(members, fn {token, e2e, client, connection_id} ->
        client =
          Enum.reduce(sent, client, fn _, client ->
            {client, update} = chain_until(client, &(&1.broadcasts != []))
            Enum.each(update.broadcasts, &(:ok = Native.client_receive(e2e, &1)))
            client
          end)

        {token, e2e, client, connection_id}
      end)
    end)
  end

  # --- Тесты ---

  test "звонок в личном: вход с блоком, эмодзи совпали, отказы ядра, уборка ушедшего",
       %{conn: conn, port: port} = ctx do
    {:ok, %{channel: %{channel_id: dm}}} =
      call(
        conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %D.OpenDirectChannelRequest{user_id: ctx.user_id},
        token: ctx.owner
      )

    {owner, _, _} = sync(port, ctx.owner)
    {fox, _, _} = sync(port, ctx.user)
    badger = Native.client_new(ctx.owner_id, "барсук")
    vixen = Native.client_new(ctx.user_id, "лиса")

    # Без блока звонок в личном не пускает: он шифруется всегда.
    assert {:ok, %{e2ee: true, last_height: -1, blocks: []}} = call_chain(conn, ctx.owner, 0, dm)
    owner = join(owner, 0, dm, "")

    assert {owner, %{reason: :VOICE_REJECT_REASON_E2E_REQUIRED}} =
             next_ephemeral(owner, :voice_rejected)

    # Клиент до Р366 (участник версии 1, без ключа ML-KEM) не входит: звонок откатился бы к одной
    # классике.
    {:ok, classical} =
      Native.client_join_block(
        Native.client_new_classical(ctx.owner_id, "старый барсук"),
        nil,
        nil
      )

    owner = join(owner, 0, dm, classical)

    assert {owner, %{reason: :VOICE_REJECT_REASON_E2E_REQUIRED}} =
             next_ephemeral(owner, :voice_rejected)

    # Первый — нулевым блоком, второй — «вхожу сам» поверх него.
    {:ok, zero} = Native.client_join_block(badger, nil, nil)
    {owner, %{connection_id: owner_conn}} = enter(owner, port, 0, dm, badger, zero)

    {fox, %{connection_id: fox_conn}} =
      enter(fox, port, 0, dm, vixen, e2e_join_block(conn, ctx.user, 0, dm, vixen))

    {owner, update} = chain_until(owner, &(&1.blocks != [] and &1.height == 1))
    assert update.departed == []
    :ok = Native.client_apply(badger, hd(update.blocks))

    # Сверка: у обоих те же 4 эмодзи и тот же общий ключ.
    [{_, _, owner, _}, {_, _, fox, _}] =
      verify(conn, 0, dm, [
        {ctx.owner, badger, owner, owner_conn},
        {ctx.user, vixen, fox, fox_conn}
      ])

    assert {:ok, [_, _, _, _] = emoji} = Native.client_emoji(badger)
    assert {:ok, ^emoji} = Native.client_emoji(vixen)
    assert Native.client_state(badger) == Native.client_state(vixen)

    # Журнал из ядра: блоки и рассылки последней высоты.
    assert {:ok, %{last_height: 1, height: 0, blocks: [_, _], broadcasts: broadcasts}} =
             call_chain(conn, ctx.user, 0, dm, 0, 0)

    assert length(broadcasts) == 4

    # Отказы: блок поверх устаревшего — журнал ушёл вперёд; чужим именем — не подходит.
    {:ok, stale} =
      Native.client_join_block(Native.client_new(ctx.user_id, "лиса-2"), zero_server(zero), nil)

    assert {:error, "aborted",
            %{code: :ERROR_CODE_CONFLICT, reason: :ERROR_REASON_VERSION_CHANGED}, _} =
             apply_block(conn, ctx.user, fox_conn, 0, dm, stale)

    {:ok, last} = call_chain(conn, ctx.owner, 0, dm)

    {:ok, impostor} =
      Native.client_join_block(
        Native.client_new(ctx.owner_id, "самозванец"),
        hd(last.blocks),
        ctx.user_id
      )

    assert {:error, "invalid_argument", _, _} =
             apply_block(conn, ctx.owner, owner_conn, 0, dm, impostor)

    # Убрать того, кто ещё в звонке, нельзя.
    {:ok, early} = Native.client_remove_block(badger, [ctx.user_id])

    assert {:error, "invalid_argument", _, _} =
             apply_block(conn, ctx.owner, owner_conn, 0, dm, early)

    # Лиса ушла: барсуку — кого убрать; он убирает, общий ключ — новый.
    {:ok, {1, before}} = Native.client_state(badger)
    _fox = leave(fox, 0, fox_conn)
    {owner, %{departed: departed}} = chain_until(owner, &(&1.departed != []))
    assert departed == [ctx.user_id]
    {:ok, removal} = Native.client_remove_block(badger, departed)
    assert {:ok, _} = apply_block(conn, ctx.owner, owner_conn, 0, dm, removal)
    {owner, update} = chain_until(owner, &(&1.blocks != []))
    assert {update.height, update.departed} == {2, []}
    :ok = Native.client_apply(badger, hd(update.blocks))
    assert {:ok, {2, after_key}} = Native.client_state(badger)
    assert after_key != before

    # Рассылка от той, кого уже нет в звонке, — не принимается: подключения в канале нет.
    assert {:error, "not_found", _, _} =
             send_broadcast(conn, ctx.user, fox_conn, 0, dm, "рассылка")

    _ = owner
  end

  test "второе устройство того же человека: журнал пишет только то, что в звонке (Р368)",
       %{conn: conn, port: port} = ctx do
    {:ok, %{channel: %{channel_id: dm}}} =
      call(
        conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %D.OpenDirectChannelRequest{user_id: ctx.user_id},
        token: ctx.owner
      )

    {phone, _, _} = sync(port, ctx.owner)
    {laptop, _, _} = sync(port, ctx.owner)
    {fox, _, _} = sync(port, ctx.user)
    badger = Native.client_new(ctx.owner_id, "барсук")
    badger_laptop = Native.client_new(ctx.owner_id, "барсук с ноутбука")
    vixen = Native.client_new(ctx.user_id, "лиса")

    {:ok, zero} = Native.client_join_block(badger, nil, nil)
    {_phone, %{connection_id: first}} = enter(phone, port, 0, dm, badger, zero)

    {fox, _} = enter(fox, port, 0, dm, vixen, e2e_join_block(conn, ctx.user, 0, dm, vixen))

    # Барсук перешёл в звонок с ноутбука: подключение телефона заменено.
    {laptop, %{connection_id: second}} =
      enter(
        laptop,
        port,
        0,
        dm,
        badger_laptop,
        e2e_join_block(conn, ctx.owner, 0, dm, badger_laptop)
      )

    assert first != second
    assert {:ok, %{last_height: 2}} = call_chain(conn, ctx.owner, 0, dm)

    # Телефон по-прежнему видит журнал и пытается войти в него снова и сверить эмодзи — отказ:
    # звонок идёт на другом устройстве; журнал не растёт.
    rejoin = e2e_join_block(conn, ctx.owner, 0, dm, badger)

    assert {:error, "failed_precondition",
            %{
              code: :ERROR_CODE_FAILED_PRECONDITION,
              reason: :ERROR_REASON_VOICE_CONNECTION_REPLACED
            }, _} = apply_block(conn, ctx.owner, first, 0, dm, rejoin)

    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_VOICE_CONNECTION_REPLACED}, _} =
             send_broadcast(conn, ctx.owner, first, 0, dm, "рассылка")

    assert {:ok, %{last_height: 2}} = call_chain(conn, ctx.owner, 0, dm)

    # Ноутбук — своим подключением, клиент лисы до Р368 — с нулём: эмодзи совпали.
    {fox, update} = chain_until(fox, &(&1.blocks != [] and &1.height == 2))
    :ok = Native.client_apply(vixen, List.last(update.blocks))

    [_, _] =
      verify(conn, 0, dm, [
        {ctx.owner, badger_laptop, laptop, second},
        {ctx.user, vixen, fox, 0}
      ])

    assert {:ok, [_, _, _, _] = emoji} = Native.client_emoji(badger_laptop)
    assert {:ok, ^emoji} = Native.client_emoji(vixen)
  end

  test "голосовой канал: флаг ставит manage_channels, смена кончает звонок, вход — с блоком",
       %{conn: conn, port: port} = ctx do
    request = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_VOICE,
      name: "голос"
    }

    {:ok, %{channel: channel}} = call(conn, @guilds, "CreateChannel", request, token: ctx.owner)
    assert channel.e2ee == false
    voice = channel.channel_id

    {fox, _, _} = sync(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)

    # Без шифрования — как прежде: без блока, журнала нет.
    fox = join(fox, ctx.guild_id, voice, "")
    {fox, server} = next_ephemeral(fox, :voice_server_updated)
    refute server.e2ee
    assert {:ok, %{e2ee: false}} = call_chain(conn, ctx.user, ctx.guild_id, voice)
    token = claims(server.token)
    webhook(port, "participant_joined", token["video"]["room"], token["sub"], token["attributes"])
    {fox, %{state: %{channel_id: ^voice}}} = next_ephemeral(fox, :voice_state_updated)

    # Флаг — только с manage_channels.
    update = %G.UpdateChannelRequest{guild_id: ctx.guild_id, channel_id: voice, e2ee: true}

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "UpdateChannel", update, token: ctx.user)

    assert {:ok, %{channel: %{e2ee: true}}} =
             call(conn, @guilds, "UpdateChannel", update, token: ctx.owner)

    # Смена флага кончает звонок.
    {fox, %{state: %{channel_id: 0}}} = next_ephemeral(fox, :voice_state_updated)

    # Теперь — только с блоком.
    fox = join(fox, ctx.guild_id, voice, "")

    assert {fox, %{reason: :VOICE_REJECT_REASON_E2E_REQUIRED}} =
             next_ephemeral(fox, :voice_rejected)

    vixen = Native.client_new(ctx.user_id, "лиса")
    badger = Native.client_new(ctx.owner_id, "барсук")

    {_fox, _} =
      enter(
        fox,
        port,
        ctx.guild_id,
        voice,
        vixen,
        e2e_join_block(conn, ctx.user, ctx.guild_id, voice, vixen)
      )

    # Блок поверх устаревшего при входе — «журнал ушёл вперёд»: взять новый и войти снова.
    {:ok, stale} = Native.client_join_block(badger, nil, nil)
    owner = join(owner, ctx.guild_id, voice, stale)

    assert {owner, %{reason: :VOICE_REJECT_REASON_E2E_STALE}} =
             next_ephemeral(owner, :voice_rejected)

    {_owner, _} =
      enter(
        owner,
        port,
        ctx.guild_id,
        voice,
        badger,
        e2e_join_block(conn, ctx.owner, ctx.guild_id, voice, badger)
      )

    assert {:ok, %{last_height: 1}} = call_chain(conn, ctx.owner, ctx.guild_id, voice)
  end

  # Нулевой блок в серверном формате — основа для устаревшего «вхожу сам».
  defp zero_server(zero) do
    {:ok, server} = Native.client_to_server(zero)
    server
  end
end
