# Голос в тестах (Ш7, Р283): поддельный LiveKit, токен и вебхук.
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
      :sys.replace_state(Voice, &%{&1 | claims: %{}, failures: 0})
    end)

    :ok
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
  def claims(token) do
    [_, payload, _] = String.split(token, ".")
    payload |> Base.url_decode64!(padding: false) |> Jason.decode!()
  end

  @doc "Подписанный вебхук LiveKit ядру; `extra` — поля события сверх участника (`track`)."
  def webhook(port, event, room, identity, attributes, extra \\ %{}) do
    body =
      %{
        "event" => event,
        "id" => Ecto.UUID.generate(),
        "room" => %{"name" => room},
        "participant" => %{"identity" => identity, "attributes" => attributes}
      }
      |> Map.merge(extra)
      |> Jason.encode!()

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
end
