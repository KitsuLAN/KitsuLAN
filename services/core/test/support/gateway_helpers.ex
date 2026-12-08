defmodule KitsulanWeb.GatewayHelpers do
  @moduledoc """
  Общая подготовка тестов шлюза: тестовый сервер, мир из владельца, гильдии
  и второго пользователя, вход клиентом и ожидание событий.

      use KitsulanWeb.ConnCase, async: false
      import KitsulanWeb.{GatewayHelpers, RpcHelpers}

      setup_all :start_gateway
      setup [:put_client_ip, :reset_runtime, :gateway_world]
  """

  import ExUnit.Callbacks, only: [on_exit: 1]
  import ExUnit.Assertions
  import KitsulanWeb.RpcHelpers

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"
  @runtime_env [
    :gateway,
    :guild_counts_interval_ms,
    :presence_full_guild_limit,
    :member_list_idle_ms
  ]

  def start_gateway(_ctx) do
    {server, port} = Client.start_server()
    on_exit(fn -> Process.exit(server, :normal) end)
    {:ok, port: port}
  end

  @doc """
  Настройки времени работы из тега `@tag env: [ключ: значение]` — до
  подготовки мира. После теста — дать сессиям, процессам гильдий и личных
  каналов доделать начатое, остановить их, дождаться, пока Presence их
  отпустит (он читает базу, пока песочница ещё жива), и сбросить настройки.
  """
  def reset_runtime(ctx) do
    for {key, value} <- Map.get(ctx, :env, []), do: Application.put_env(:kitsulan, key, value)

    on_exit(fn ->
      supervisors = [
        KitsulanWeb.Gateway.Supervisor,
        Kitsulan.Direct.Supervisor,
        Guilds.Supervisor,
        Guilds.MemberLists
      ]

      # Сначала дать доделать начатое: процесс, убитый посреди запроса,
      # роняет общее соединение песочницы, и следующий запрос падает.
      for sup <- supervisors, {_, pid, _, _} <- DynamicSupervisor.which_children(sup) do
        try do
          :sys.get_state(pid)
        catch
          :exit, _ -> :ok
        end
      end

      for sup <- supervisors,
          {_, pid, _, _} <- DynamicSupervisor.which_children(sup),
          do: DynamicSupervisor.terminate_child(sup, pid)

      # Отметку ушедшей сессии снимает шард трекера по её `EXIT` и шлёт Presence `{:diff}` —
      # сначала дождаться шардов, потом Presence.
      for {_, pid, :worker, _} <- Supervisor.which_children(Kitsulan.Presence.Tracker),
          is_pid(pid),
          do: :sys.get_state(pid)

      :sys.get_state(Kitsulan.Presence)
      for key <- @runtime_env, do: Application.delete_env(:kitsulan, key)
    end)
  end

  @doc """
  Владелец; гильдия с #общий и #тайный (закрыт для @everyone); второй
  пользователь `fox` по инвайту.
  """
  def gateway_world(%{conn: conn}) do
    setup_request = %Inst.SetupInstanceRequest{
      setup_code: SetupCode.issue(),
      instance_name: "Нора",
      admin_username: "owner",
      admin_password: "пароль-владельца"
    }

    {:ok, setup} =
      call(conn, "kitsulan.instance.v1.InstanceService", "SetupInstance", setup_request)

    owner = setup.session.token

    create = %G.CreateGuildRequest{
      name: "Нора",
      initial_channels: [
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "общий"},
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "тайный"}
      ]
    }

    {:ok, %{guild: guild}} = call(conn, @guilds, "CreateGuild", create, token: owner)
    {:ok, state} = Guilds.state(guild.guild_id)
    channels = Map.new(state.channels, fn {id, c} -> {c.name, id} end)

    # Мир — без системного канала (Р364): тесты считают сообщения «общего» без «лиса вошла».
    :ok = quiet_joins(conn, guild.guild_id, owner)

    hide = %G.SetPermissionOverwriteRequest{
      guild_id: guild.guild_id,
      channel_id: channels["тайный"],
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: guild.guild_id,
        deny: Permissions.mask([:view_channel])
      }
    }

    {:ok, _} = call(conn, @guilds, "SetPermissionOverwrite", hide, token: owner)

    invite = %G.CreateInviteRequest{guild_id: guild.guild_id}
    {:ok, %{invite: invite}} = call(conn, @guilds, "CreateInvite", invite, token: owner)

    register = %Id.RegisterRequest{
      username: "fox",
      password: "пароль-лисы",
      instance_invite: invite.code
    }

    {:ok, user} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)

    {:ok,
     owner: owner,
     owner_id: setup.admin.user_id,
     user: user.session.token,
     user_id: user.user.user_id,
     guild_id: guild.guild_id,
     public: channels["общий"],
     secret: channels["тайный"]}
  end

  @doc """
  Новая сессия (`Sync`, Ш5.3б): `known` — что у клиента уже есть,
  `%{account_version: …, guilds: [{guild_id, version} | {guild_id, version,
  lobby_version}]}`; по умолчанию —
  ничего, ответ несёт всё.
  """
  def sync(port, token, status \\ :PRESENCE_STATUS_UNSPECIFIED, known \\ %{}) do
    client = Client.connect(port)
    {client, %GW.ServerFrame{kind: {:hello, hello}}} = Client.recv(client)

    sync = %GW.Sync{
      token: token,
      protocol_version: 1,
      status: status,
      account_version: Map.get(known, :account_version, 0),
      guilds:
        for guild <- Map.get(known, :guilds, []) do
          {id, version, lobby} =
            case guild do
              {id, version} -> {id, version, 0}
              {_id, _version, _lobby} = known -> known
            end

          %GW.GuildVersion{guild_id: id, version: version, lobby_version: lobby}
        end,
      instance_version: Map.get(known, :instance_version, 0),
      # `known.client` — что клиент говорит о себе (`ClientInfo`), например телефон.
      client: Map.get(known, :client),
      # `known.passive` — пассивный режим с начала сессии (Р367).
      passive: Map.get(known, :passive, false)
    }

    client = Client.send_frame(client, %GW.ClientFrame{kind: {:sync, sync}})

    {client, %GW.ServerFrame{seq: 0, kind: {:synced, synced}}} = Client.recv(client)
    {client, synced, hello}
  end

  @doc "Кадр клиента одного вида: `send(client, :start_typing, %GW.StartTyping{…})`."
  def send_kind(client, kind, frame),
    do: Client.send_frame(client, %GW.ClientFrame{kind: {kind, frame}})

  def say(conn, token, channel, content, nonce \\ 0) do
    request = %M.SendMessageRequest{
      channel_id: channel,
      content: content,
      nonce: nonce
    }

    {:ok, sent} = call(conn, @messages, "SendMessage", request, token: token)
    sent
  end

  @doc "Следующее долговечное событие (`seq` > 0); мимолётные пропускаются."
  def next_event(client, timeout \\ 2_000) do
    Client.recv_until(
      client,
      &match?(%GW.ServerFrame{seq: seq, kind: {:event, _}} when seq > 0, &1),
      timeout
    )
  end

  @doc "Следующее мимолётное событие вида `kind` — `{клиент, событие | :timeout}`."
  def next_ephemeral(client, kind, timeout \\ 2_000) do
    case Client.recv_until(
           client,
           &match?(%GW.ServerFrame{kind: {:event, %{kind: {^kind, _}}}}, &1),
           timeout
         ) do
      {client, %GW.ServerFrame{seq: 0, kind: {:event, %{kind: {^kind, event}}}}} ->
        {client, event}

      {client, :timeout} ->
        {client, :timeout}

      {_client, frame} ->
        flunk("мимолётное событие с seq: #{inspect(frame)}")
    end
  end
end
