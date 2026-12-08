defmodule KitsulanWeb.GatewayPassiveTest do
  @moduledoc """
  Р367, шаг 3: пассивный режим сессии — головы каналов вне фокуса вместо событий о сообщениях, что
  приходит целиком, «печатает…», присутствие, счётчики и голос, смена фокуса и режима, `Resumed`.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers, VoiceHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Settings.V1, as: S
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"
  @settings "kitsulan.settings.v1.SettingsService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Головы и счётчики — без ожидания в 10 и 5 с.
  @moduletag env: [gateway: [heads_interval_ms: 300], guild_counts_interval_ms: 100]

  defp passive(port, token),
    do: sync(port, token, :PRESENCE_STATUS_UNSPECIFIED, %{passive: true})

  defp focus(client, guild_id, channel_ids, passive \\ true),
    do:
      send_kind(client, :focus, %GW.Focus{
        passive: passive,
        guild_id: guild_id,
        channel_ids: channel_ids
      })

  # Всё, что пришло, пока кадры идут чаще `ms`, — события по порядку.
  defp drain(client, ms \\ 300, acc \\ []) do
    case Client.recv(client, ms) do
      {client, :timeout} -> {client, Enum.reverse(acc)}
      {client, %GW.ServerFrame{kind: {:event, %{kind: kind}}}} -> drain(client, ms, [kind | acc])
      {client, _other} -> drain(client, ms, acc)
    end
  end

  defp kinds(events), do: Enum.map(events, &elem(&1, 0))
  defp contents(events), do: for({:message_created, e} <- events, do: e.message.content)
  defp heads(events), do: for({:channel_heads, e} <- events, do: e.heads)
  defp voice(events), do: for({:voice_state_updated, e} <- events, do: e.state)

  defp voice_channel(%{conn: conn} = ctx) do
    request = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_VOICE,
      name: "голос"
    }

    {:ok, %{channel: channel}} = call(conn, @guilds, "CreateChannel", request, token: ctx.owner)
    {:ok, voice: channel.channel_id}
  end

  # Вход в голос: токен, подтверждение LiveKit; `{клиент, номер подключения}`.
  defp enter(client, ctx, port) do
    update = %GW.UpdateVoiceState{guild_id: ctx.guild_id, channel_id: ctx.voice}
    client = send_kind(client, :update_voice_state, update)
    {client, server} = next_ephemeral(client, :voice_server_updated)
    token = claims(server.token)
    webhook(port, "participant_joined", token["video"]["room"], token["sub"], token["attributes"])
    {client, server.connection_id}
  end

  defp leave(client, ctx, connection_id) do
    update = %GW.UpdateVoiceState{guild_id: ctx.guild_id, connection_id: connection_id}
    send_kind(client, :update_voice_state, update)
  end

  test "вне фокуса — голова канала вместо сообщения, в фокусе — целиком",
       %{conn: conn, port: port} = ctx do
    {fox, _, _} = passive(port, ctx.user)
    {fox, _} = drain(fox)

    sent = say(conn, ctx.owner, ctx.public, "вне фокуса")
    # Тайный канал лисе не виден — и головы нет.
    say(conn, ctx.owner, ctx.secret, "тайное")
    {fox, events} = drain(fox)
    assert [{:channel_heads, %{heads: [head]}}] = events

    assert {head.guild_id, head.channel_id, head.last_message_id, head.pts} ==
             {ctx.guild_id, ctx.public, sent.message.message_id, sent.pts}

    fox = focus(fox, ctx.guild_id, [ctx.public])
    say(conn, ctx.owner, ctx.public, "в фокусе")
    {_fox, events} = drain(fox)
    assert contents(events) == ["в фокусе"]
    assert heads(events) == []
  end

  test "головы копятся: не чаще интервала, на момент отправки", %{conn: conn, port: port} = ctx do
    Application.put_env(:kitsulan, :gateway, heads_interval_ms: 1_000)
    {fox, _, _} = passive(port, ctx.user)
    {fox, _} = drain(fox)

    # После затишья — сразу.
    first = say(conn, ctx.owner, ctx.public, "раз")
    {fox, [{:channel_heads, %{heads: [head]}}]} = drain(fox, 300)
    assert head.last_message_id == first.message.message_id

    # Дальше — одним кадром: удалённое последнее сдвинуло голову назад.
    second = say(conn, ctx.owner, ctx.public, "два")

    delete = %M.DeleteMessagesRequest{
      channel_id: ctx.public,
      message_ids: [second.message.message_id]
    }

    {:ok, _} = call(conn, @messages, "DeleteMessages", delete, token: ctx.owner)
    assert {fox, []} = drain(fox, 300)

    {_fox, [{:channel_heads, %{heads: [head]}}]} = drain(fox, 1_500)
    assert head.last_message_id == first.message.message_id
    assert head.pts > second.pts
  end

  test "упоминание и @everyone — целиком; «все сообщения» — только выбранные явно (Р373)",
       %{conn: conn, port: port} = ctx do
    {fox, _, _} = passive(port, ctx.user)
    {fox, _} = drain(fox)

    say(conn, ctx.owner, ctx.public, "<@#{ctx.user_id}> привет")
    say(conn, ctx.owner, ctx.public, "@everyone сбор")
    say(conn, ctx.owner, ctx.public, "просто так")
    {fox, events} = drain(fox)
    assert contents(events) == ["<@#{ctx.user_id}> привет", "@everyone сбор"]
    assert [[%{channel_id: channel_id}]] = heads(events)
    assert channel_id == ctx.public

    all = %S.SetNotificationSettingsRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.public,
      level: :NOTIFICATION_LEVEL_ALL,
      issued_at_ms: System.os_time(:millisecond)
    }

    {:ok, _} = call(conn, @settings, "SetNotificationSettings", all, token: ctx.user)
    {fox, _} = drain(fox)
    say(conn, ctx.owner, ctx.public, "всё подряд")
    {fox, events} = drain(fox)
    assert contents(events) == ["всё подряд"]

    inherit = %{all | level: :NOTIFICATION_LEVEL_UNSPECIFIED, issued_at_ms: all.issued_at_ms + 1}
    {:ok, _} = call(conn, @settings, "SetNotificationSettings", inherit, token: ctx.user)
    {fox, _} = drain(fox)
    say(conn, ctx.owner, ctx.public, "снова головой")
    {_fox, events} = drain(fox)
    assert contents(events) == []
    assert [[_head]] = heads(events)
  end

  test "«печатает…» — только каналов в фокусе", %{conn: conn, port: port} = ctx do
    {fox, _, _} = passive(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)
    {fox, _} = drain(fox)
    typing = %GW.StartTyping{guild_id: ctx.guild_id, channel_id: ctx.public}

    owner = send_kind(owner, :start_typing, typing)
    {fox, events} = drain(fox)
    refute :typing_started in kinds(events)

    # Сообщение снимает паузу между «печатает…» одного человека.
    fox = focus(fox, ctx.guild_id, [ctx.public])
    say(conn, ctx.owner, ctx.public, "написал")
    {fox, _} = drain(fox)
    _owner = send_kind(owner, :start_typing, typing)
    {_fox, %{user_id: user_id}} = next_ephemeral(fox, :typing_started)
    assert user_id == ctx.owner_id
  end

  test "присутствие — по слежке, счётчики — открытого сообщества; накопленное — когда стало нужно",
       %{port: port} = ctx do
    {fox, _, _} = passive(port, ctx.user)
    {fox, _} = drain(fox)

    {owner, _, _} = sync(port, ctx.owner)
    {fox, events} = drain(fox)
    refute :presence_updated in kinds(events)
    refute :guild_counts_updated in kinds(events)

    # Открыл сообщество — его счётчики сразу.
    fox = focus(fox, ctx.guild_id, [])
    {fox, events} = drain(fox)
    assert [{:guild_counts_updated, counts}] = events
    assert {counts.guild_id, counts.online_count} == {ctx.guild_id, 2}

    # Следит за владельцем — его статус сразу, дальше — изменения.
    fox =
      send_kind(fox, :watch_presence, %GW.WatchPresence{
        guild_id: ctx.guild_id,
        user_ids: [ctx.owner_id]
      })

    {fox, %{presence: p}} = next_ephemeral(fox, :presence_updated)
    assert {p.user_id, p.status} == {ctx.owner_id, :PRESENCE_STATUS_ONLINE}

    _owner = send_kind(owner, :update_presence, %GW.UpdatePresence{status: :PRESENCE_STATUS_IDLE})
    {_fox, %{presence: %{status: :PRESENCE_STATUS_IDLE}}} = next_ephemeral(fox, :presence_updated)
  end

  test "обычный режим кадром Focus — без переподключения, накопленное сразу",
       %{conn: conn, port: port} = ctx do
    Application.put_env(:kitsulan, :gateway, heads_interval_ms: 5_000)
    {fox, _, _} = passive(port, ctx.user)
    {owner, _, _} = sync(port, ctx.owner)
    {fox, _} = drain(fox)

    say(conn, ctx.owner, ctx.public, "раз")
    {fox, [{:channel_heads, _}]} = drain(fox, 300)
    second = say(conn, ctx.owner, ctx.public, "два")
    assert {fox, []} = drain(fox, 300)

    # Голова «два» не ждёт интервала; статус владельца и счётчики — тоже сразу.
    fox = focus(fox, 0, [], false)
    {fox, events} = drain(fox)
    assert [[head]] = heads(events)
    assert head.last_message_id == second.message.message_id
    assert :presence_updated in kinds(events)
    assert :guild_counts_updated in kinds(events)

    say(conn, ctx.owner, ctx.public, "три")
    {_fox, events} = drain(fox)
    assert contents(events) == ["три"]
    Client.close(owner)
  end

  test "без соединения головы копятся и приходят после Resumed; буфер их не держит",
       %{conn: conn, port: port} = ctx do
    {fox, ready, _} = passive(port, ctx.user)
    {fox, _} = drain(fox)
    Client.close(fox)

    sent = say(conn, ctx.owner, ctx.public, "пока не было")
    Process.sleep(100)

    fox = Client.connect(port)
    {fox, %GW.ServerFrame{kind: {:hello, _}}} = Client.recv(fox)
    resume = %GW.Resume{token: ctx.user, session_id: ready.session_id, last_seq: 0}
    fox = Client.send_frame(fox, %GW.ClientFrame{kind: {:resume, resume}})
    {fox, %GW.ServerFrame{kind: {:resumed, _}}} = Client.recv(fox)

    {_fox, events} = drain(fox)
    assert contents(events) == []
    assert [[head]] = heads(events)
    assert head.last_message_id == sent.message.message_id
  end

  describe "голос" do
    setup [:fake_livekit, :voice_channel]

    test "открытого сообщества и своего; накопленное с уходами — когда стало нужно",
         %{port: port} = ctx do
      {fox, _, _} = passive(port, ctx.user)
      {owner, _, _} = sync(port, ctx.owner)
      {fox, _} = drain(fox)

      # Хозяин вошёл в голос сообщества, которое лиса не открыла, — ей ничего.
      {owner, owner_connection} = enter(owner, ctx, port)
      {fox, events} = drain(fox)
      assert voice(events) == []

      # Открыла — его голос сразу.
      fox = focus(fox, ctx.guild_id, [])
      {fox, events} = drain(fox)
      assert [joined] = voice(events)
      assert {joined.user_id, joined.channel_id} == {ctx.owner_id, ctx.voice}

      # Ушла — хозяин вышел без неё; вернулась — его уход.
      fox = focus(fox, 0, [])
      _owner = leave(owner, ctx, owner_connection)
      {fox, events} = drain(fox)
      assert voice(events) == []

      fox = focus(fox, ctx.guild_id, [])
      {fox, events} = drain(fox)
      assert [left] = voice(events)
      assert {left.user_id, left.channel_id} == {ctx.owner_id, 0}

      # Сама в голосе — голос этого сообщества приходит и вне фокуса.
      fox = focus(fox, 0, [])
      {fox, _connection} = enter(fox, ctx, port)
      {fox, events} = drain(fox)
      assert [%{user_id: user_id}] = voice(events)
      assert user_id == ctx.user_id

      {owner, _, _} = sync(port, ctx.owner)
      {_owner, _} = enter(owner, ctx, port)
      {_fox, events} = drain(fox)
      assert [%{user_id: user_id}] = voice(events)
      assert user_id == ctx.owner_id
    end

    test "свой голос с другого устройства без соединения — после Resumed и вне фокуса",
         %{port: port} = ctx do
      {fox, ready, _} = passive(port, ctx.user)
      {fox, _} = drain(fox)
      Client.close(fox)
      Process.sleep(100)

      {other, _, _} = sync(port, ctx.user)
      {_other, connection_id} = enter(other, ctx, port)
      Process.sleep(200)

      fox = Client.connect(port)
      {fox, %GW.ServerFrame{kind: {:hello, _}}} = Client.recv(fox)
      resume = %GW.Resume{token: ctx.user, session_id: ready.session_id, last_seq: 0}
      fox = Client.send_frame(fox, %GW.ClientFrame{kind: {:resume, resume}})

      {_fox, events} = drain(fox)
      assert [own] = voice(events)
      assert {own.user_id, own.connection_id} == {ctx.user_id, connection_id}
    end
  end
end
