defmodule KitsulanWeb.Rpc.DirectoryPeersTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Ecto.Query
  alias Kitsulan.Home.V1, as: H
  alias Kitsulan.Guilds.{DirectoryPeers, DirectorySync}
  alias Kitsulan.Instance.Key
  alias Kitsulan.Repo
  @origin "https://partner.example:8443"
  @service "kitsulan.home.v1.HomeService"
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup do
    old = Application.get_env(:kitsulan, :directory_origins, "")

    Application.put_env(
      :kitsulan,
      :directory_origins,
      @origin <> "/,http://others.example,https://other.example/path"
    )

    Application.put_env(:kitsulan, :directory_http_options, adapter: __MODULE__)

    on_exit(fn ->
      Application.put_env(:kitsulan, :directory_origins, old)
      Application.delete_env(:kitsulan, :directory_http_options)
    end)

    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    Process.put(:peer_signer, {pub, priv})
    %{pub: pub, priv: priv, hex: Base.encode16(pub, case: :lower)}
  end

  defp rpc(c, name, r), do: call(c.conn, @service, name, r, token: c.owner)

  defp set(c, key, version \\ 0),
    do:
      rpc(c, "SetDirectoryPeer", %H.SetDirectoryPeerRequest{
        origin: @origin,
        public_key: key,
        version: version
      })

  defp enable(c) do
    assert {:ok, _} = set(c, c.hex)
    [peer] = DirectoryPeers.enabled()
    peer
  end

  defp sign(data, key), do: :crypto.sign(:eddsa, :none, data, [key, :ed25519])

  defp challenge(c, delta \\ 0) do
    req = %H.ExchangeDirectoryRequest{
      public_key: c.pub,
      nonce: :crypto.strong_rand_bytes(32),
      issued_at_ms: System.system_time(:millisecond) + delta
    }

    %{req | signature: sign(DirectoryPeers.challenge(req, Key.public_key()), c.priv)}
  end

  defp export(c, r), do: call(c.conn, @service, "ExchangeDirectory", r)

  defp listing do
    %H.DirectoryListing{
      guild_id: 123,
      name: "Соседи",
      content_warning: true,
      warning_text: "Текст",
      details: %H.DirectoryDetails{
        category: "gaming",
        language: "ru",
        description: "Игры по пятницам",
        tags: ["Клуб"],
        share_with_partners: true
      }
    }
  end

  defp imported(c, query \\ ""),
    do:
      call(
        c.conn,
        @service,
        "ListDirectory",
        %H.ListDirectoryRequest{view: :DIRECTORY_VIEW_PARTNERS, query: query},
        token: c.user
      )

  # Второй ключ принадлежит только имитатору партнёра. Проверяем байты обеих подписей.
  def run(req) do
    {pub, priv} = Process.get(:peer_signer)
    r = H.ExchangeDirectoryRequest.decode(req.body)
    assert req.options.redirect == false
    assert Req.Request.get_header(req, "authorization") == []
    assert URI.to_string(req.url) == @origin <> "/rpc/" <> @service <> "/ExchangeDirectory"
    assert r.public_key == Key.public_key()
    assert DirectoryPeers.verify(r.public_key, DirectoryPeers.challenge(r, pub), r.signature)
    items = Process.get(:items, [listing()])
    payload = H.DirectoryExport.encode(%H.DirectoryExport{listings: items})
    signature = sign(DirectoryPeers.answer(r, payload), priv)

    body =
      H.ExchangeDirectoryResponse.encode(%H.ExchangeDirectoryResponse{
        payload: payload,
        signature: Process.get(:signature, signature)
      })

    send(self(), {:signed, signature})
    {req, Req.Response.new(status: 200, body: body)}
  end

  test "настройки только для администратора, ключи и адреса", c do
    assert DirectoryPeers.origins() == [@origin]

    assert {:error, "permission_denied", _, _} =
             call(c.conn, @service, "ListDirectoryPeers", %H.ListDirectoryPeersRequest{},
               token: c.user
             )

    assert {:error, "permission_denied", _, _} =
             call(
               c.conn,
               @service,
               "SetDirectoryPeer",
               %H.SetDirectoryPeerRequest{origin: @origin, public_key: c.hex},
               token: c.user
             )

    assert {:error, "invalid_argument", _, _} =
             rpc(c, "SetDirectoryPeer", %H.SetDirectoryPeerRequest{
               origin: "https://other.example",
               public_key: c.hex
             })

    for key <- ["bad", Base.encode16(Key.public_key())] do
      assert {:error, "invalid_argument", _, _} = set(c, key)
    end

    assert {:error, "permission_denied", _, _} = export(c, challenge(c))
    peer = enable(c)

    assert {:ok, %{peers: [%{public_key: hex}]}} =
             rpc(c, "ListDirectoryPeers", %H.ListDirectoryPeersRequest{})

    assert hex == c.hex
    assert {:error, "aborted", _, _} = set(c, "")
    assert {:ok, _} = set(c, "", peer.version)
    assert {:error, "permission_denied", _, _} = export(c, challenge(c))
  end

  test "предпросмотр виден локально, в подписанной карточке партнёра его нет", c do
    enable(c)

    assert {:ok, %{channels: channels}} =
             rpc(c, "ListDirectoryChannels", %H.ListDirectoryChannelsRequest{guild_id: c.guild_id})

    assert ch = Enum.find(channels, &(&1.channel_id == c.public))
    refute Enum.any?(channels, &(&1.channel_id == c.secret))

    assert {:ok, _} =
             rpc(c, "SubmitDirectory", %H.SubmitDirectoryRequest{
               guild_id: c.guild_id,
               details: listing().details,
               preview: ch
             })

    assert {:ok, %{cards: [card]}} =
             rpc(c, "ListDirectory", %H.ListDirectoryRequest{view: :DIRECTORY_VIEW_PENDING})

    assert {:ok, _} =
             rpc(c, "ReviewDirectory", %H.ReviewDirectoryRequest{
               guild_id: c.guild_id,
               version: card.version,
               approve_sharing: true,
               approve_preview: true,
               decision: :DIRECTORY_STATUS_APPROVED
             })

    assert {:ok, %{cards: [%{preview: %{name: name, channel_id: 0}}]}} =
             rpc(c, "ListDirectory", %H.ListDirectoryRequest{view: :DIRECTORY_VIEW_PUBLIC})

    assert name == ch.name
    assert {:ok, %{payload: bytes}} = export(c, challenge(c))
    expected = %H.DirectoryListing{guild_id: c.guild_id, name: card.name, details: card.details}
    assert bytes == H.DirectoryExport.encode(%H.DirectoryExport{listings: [expected]})
  end

  test "согласие владельца, модерация, подпись, защита от повтора и отзыв", c do
    enable(c)
    assert {:error, "permission_denied", _, _} = export(c, challenge(c, -70_000))
    r = challenge(c)
    assert {:error, "permission_denied", _, _} = export(c, %{r | before_id: 543})
    assert {:ok, _} = export(c, r)
    assert {:error, "permission_denied", _, _} = export(c, r)

    for {share, offset} <- [{false, 10}, {true, 20}] do
      details = %{listing().details | share_with_partners: share}

      assert {:ok, _} =
               rpc(c, "SubmitDirectory", %H.SubmitDirectoryRequest{
                 guild_id: c.guild_id,
                 details: details
               })

      assert {:ok, %{payload: ""}} = export(c, challenge(c, offset))

      assert {:ok, %{cards: [card]}} =
               rpc(c, "ListDirectory", %H.ListDirectoryRequest{view: :DIRECTORY_VIEW_PENDING})

      assert card.details.share_with_partners == share

      if share do
        assert {:error, "invalid_argument", _, _} =
                 rpc(c, "ReviewDirectory", %H.ReviewDirectoryRequest{
                   guild_id: c.guild_id,
                   version: card.version,
                   decision: :DIRECTORY_STATUS_APPROVED
                 })
      end

      assert {:ok, _} =
               rpc(c, "ReviewDirectory", %H.ReviewDirectoryRequest{
                 guild_id: c.guild_id,
                 version: card.version,
                 approve_sharing: share,
                 decision: :DIRECTORY_STATUS_APPROVED
               })

      assert {:ok, %{guild: %{media_filter_required: true}}} = Kitsulan.Guilds.state(c.guild_id)

      request = challenge(c, offset + 1)
      assert {:ok, response} = export(c, request)

      assert DirectoryPeers.verify(
               Key.public_key(),
               DirectoryPeers.answer(request, response.payload),
               response.signature
             )

      assert Enum.map(H.DirectoryExport.decode(response.payload).listings, & &1.guild_id) ==
               if(share, do: [c.guild_id], else: [])

      assert {:ok, %{cards: matches}} =
               rpc(c, "ListDirectory", %H.ListDirectoryRequest{
                 view: :DIRECTORY_VIEW_PUBLIC,
                 shared_guild_id: c.guild_id
               })

      assert length(matches) == if(share, do: 1, else: 0)

      assert {:ok, %{cards: [approved]}} =
               rpc(c, "ListDirectory", %H.ListDirectoryRequest{
                 view: :DIRECTORY_VIEW_PUBLIC
               })

      assert {:ok, _} =
               rpc(c, "WithdrawDirectory", %H.WithdrawDirectoryRequest{
                 guild_id: c.guild_id,
                 version: approved.version
               })

      assert {:ok, %{guild: %{media_filter_required: false}}} = Kitsulan.Guilds.state(c.guild_id)

      assert {:ok, %{payload: ""}} = export(c, challenge(c, offset + 2))
    end
  end

  test "локальный поиск, нет ретрансляции, старый ответ не заменяет снимок", c do
    peer = enable(c)
    assert {:ok, 1} = DirectorySync.pull(peer)
    assert_received {:signed, sig}

    assert {:ok,
            %{
              cards: [
                %{
                  partner_origin: @origin,
                  name: "Соседи",
                  member: false,
                  joinable: false,
                  content_warning: true
                }
              ]
            }} = imported(c, "КЛУБ")

    assert {:ok, %{cards: []}} = imported(c, "другое")
    assert {:ok, %{payload: ""}} = export(c, challenge(c))
    Process.put(:items, [])
    Process.put(:signature, sig)
    assert :error = DirectorySync.pull(peer)
    assert {:ok, %{cards: [_]}} = imported(c)
    Process.delete(:signature)
    assert {:ok, 0} = DirectorySync.pull(peer)
    assert {:ok, %{cards: []}} = imported(c)
  end

  test "невалидная страница и потеря доверия не заменяют снимок", c do
    peer = enable(c)
    assert {:ok, 1} = DirectorySync.pull(peer)

    for items <- [
          [listing(), listing()],
          [%{listing() | details: %{listing().details | share_with_partners: false}}],
          [%{listing() | name: ""}]
        ] do
      Process.put(:items, items)
      assert :error = DirectorySync.pull(peer)
      assert {:ok, %{cards: [_]}} = imported(c)
    end

    Process.delete(:items)
    assert {:ok, _} = set(c, "", peer.version)
    enable(c)
    assert {:error, :disconnected} = DirectorySync.pull(peer)
    assert {:ok, %{cards: []}} = imported(c)
  end

  test "истечение снимка, удаление из списка хостера и отзыв партнёра", c do
    peer = enable(c)
    assert {:ok, 1} = DirectorySync.pull(peer)

    Repo.update_all(from(p in DirectoryPeers, where: p.origin == @origin),
      set: [synced_at: System.system_time(:second) - 301]
    )

    assert {:ok, %{cards: []}} = imported(c)
    DirectorySync.expire()
    assert Repo.aggregate("directory_imports", :count) == 0
    assert {:ok, 1} = DirectorySync.pull(peer)
    Application.put_env(:kitsulan, :directory_origins, "")
    assert {:ok, %{cards: []}} = imported(c)
    assert {:error, "permission_denied", _, _} = export(c, challenge(c))
    assert {:ok, _} = set(c, "", peer.version)
    assert Repo.aggregate("directory_imports", :count) == 0
  end
end
