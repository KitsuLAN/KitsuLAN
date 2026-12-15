# Голос в тестах (Ш7, Р283): поддельный LiveKit, токен и вебхук.
defmodule KitsulanWeb.FakeLiveKit do
  @moduledoc """
  Поддельный LiveKit для тестов голоса: Server API (Twirp) по комнатам из `Agent` (`agent:` —
  имя, по умолчанию `:fake_livekit`; узлы Р341 — каждый со своим) и `/` для проверки здоровья.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(%{path_info: ["twirp", "livekit.RoomService", method]} = conn, opts) do
    agent = Keyword.get(opts, :agent, :fake_livekit)
    {:ok, body, conn} = read_body(conn)
    body = Jason.decode!(body)
    auth = conn |> get_req_header("authorization") |> List.first()
    # Вызов в фоне мог прийти уже после теста.
    rooms =
      if Process.whereis(agent) do
        Agent.update(agent, &%{&1 | calls: &1.calls ++ [{method, body, auth}]})
        Agent.get(agent, & &1.rooms)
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

  def call(%{path_info: []} = conn, _opts), do: send_resp(conn, 200, "OK")
end

defmodule KitsulanWeb.VoiceHelpers do
  @moduledoc """
  Помощники тестов голоса: поддельный LiveKit, разбор токена, вебхук LiveKit, блок входа в
  зашифрованный звонок (Ш7д).
  """

  alias Kitsulan.Voice
  alias Kitsulan.Voice.E2E.Native
  alias Kitsulan.Voice.V1, as: VoiceV1

  @doc "Поддельный LiveKit (`KitsulanWeb.FakeLiveKit`) вместо настоящего — на время теста."
  def fake_livekit(_ctx) do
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

    ExUnit.Callbacks.on_exit(fn ->
      Application.put_env(:kitsulan, :voice, previous)
      :sys.replace_state(Voice, &%{&1 | claims: %{}, failures: %{}})
      :ets.delete_all_objects(:kitsulan_voice_nodes)

      # Без чтения базы: песочница теста ещё не откатилась.
      Kitsulan.Voice.Nodes.forget()
    end)

    :ok
  end

  @doc """
  Узел друга (Р341) с поддельным LiveKit: `%{node:, port:, server:, agent:}`. `opts` — поля узла
  (`e2ee_only:` и прочие), название — `name`.
  """
  def fake_node(name, opts \\ []) do
    agent = :"fake_livekit_#{System.unique_integer([:positive])}"
    {:ok, _} = Agent.start_link(fn -> %{calls: [], rooms: %{}} end, name: agent)

    {:ok, server} =
      Bandit.start_link(
        plug: {KitsulanWeb.FakeLiveKit, agent: agent},
        port: 0,
        startup_log: false
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    attrs = Map.merge(%{name: name, url: "http://127.0.0.1:#{port}"}, Map.new(opts))
    {:ok, node} = Kitsulan.Voice.Nodes.create(:cli, attrs)
    %{node: node, port: port, server: server, agent: agent}
  end

  @doc """
  Журнал звонка глазами `token` (`GetCallChain`): `from_height` -1 — только последний блок,
  `from_broadcast` -1 — без рассылок.
  """
  def call_chain(conn, token, guild_id, channel_id, from_height \\ -1, from_broadcast \\ -1) do
    request = %VoiceV1.GetCallChainRequest{
      call: %VoiceV1.CallRef{guild_id: guild_id, channel_id: channel_id},
      from_height: from_height,
      from_broadcast: from_broadcast
    }

    KitsulanWeb.RpcHelpers.call(conn, "kitsulan.voice.v1.VoiceService", "GetCallChain", request,
      token: token
    )
  end

  @doc """
  Блок входа в зашифрованный звонок (Ш7д) участника `e2e` (`Native.client_new/2`): нулевой, если
  журнала нет, иначе «вхожу сам» поверх последнего блока.
  """
  def e2e_join_block(conn, token, guild_id, channel_id, e2e) do
    {:ok, view} = call_chain(conn, token, guild_id, channel_id)
    {:ok, block} = Native.client_join_block(e2e, List.last(view.blocks), nil)
    block
  end

  @doc "Поля токена LiveKit (JWT)."
  def entrance_wav(ms) do
    size = ms * 16

    <<"RIFF", size + 36::little-32, "WAVEfmt ", 16::little-32, 1::little-16, 1::little-16,
      8000::little-32, 16000::little-32, 2::little-16, 16::little-16, "data", size::little-32,
      0::size(size)-unit(8)>>
  end

  def claims(token) do
    [_, payload, _] = String.split(token, ".")
    payload |> Base.url_decode64!(padding: false) |> Jason.decode!()
  end

  @doc "Подписанный вебхук LiveKit ядру; `extra` — поля события сверх участника (`track`)."
  def webhook(port, event, room, identity, attributes, extra \\ %{}),
    do: node_webhook(Kitsulan.Voice.Keys.get(), port, event, room, identity, attributes, extra)

  @doc "Вебхук узла (Р341), подписанный его ключом `{ключ, секрет}`."
  def node_webhook({key, secret}, port, event, room, identity, attributes, extra \\ %{}) do
    body =
      %{
        "event" => event,
        "id" => Ecto.UUID.generate(),
        "room" => %{"name" => room},
        "participant" => %{"identity" => identity, "attributes" => attributes}
      }
      |> Map.merge(extra)
      |> Jason.encode!()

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
end
