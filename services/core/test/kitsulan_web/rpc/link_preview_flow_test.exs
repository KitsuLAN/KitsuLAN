# Поддельный Kitsunebi для превью: карточки по адресу, ссылки на картинки — как у вложений.
defmodule KitsulanWeb.Rpc.FakePreviews do
  @moduledoc false
  use Plug.Router

  alias Kitsulan.Instance.Key

  plug :match
  plug Plug.Parsers, parsers: [:json], json_decoder: Jason
  plug :dispatch

  @page_image String.duplicate("a", 64)
  @picture String.duplicate("c", 64)

  def page_image, do: @page_image
  def picture, do: @picture

  post "/v1/ns/:ns/previews" do
    claims = verify!(conn)
    true = claims["namespace"] == ns and claims["action"] == "cas:preview"
    url = conn.body_params["url"]
    Agent.update(:fake_previews, &[{"preview", ns, url} | &1])

    case URI.parse(url).path do
      "/gallery/" <> count ->
        true = conn.body_params["gallery"]

        images =
          for i <- 1..String.to_integer(count),
              do: %{blake3: Base.encode16(<<i::256>>, case: :lower)}

        json(conn, %{
          type: "article",
          title: "Gallery",
          url: url,
          image: hd(images),
          images: [hd(images) | images]
        })

      "/page" ->
        json(conn, %{
          type: "article",
          url: url,
          title: "Лисьи огни",
          description: "О кицунэ",
          site_name: "Лисий сайт",
          color: 0xFF8800,
          image: %{blake3: @page_image, size: 1, mime: "image/webp", meta: %{}}
        })

      "/plain" ->
        json(conn, %{type: "link", url: url, title: "Только заголовок", image: nil})

      "/picture.png" ->
        json(conn, %{type: "image", url: url, image: %{blake3: @picture}})

      _ ->
        send_resp(conn, 204, "")
    end
  end

  post "/v1/ns/:ns/blob/:hex/:action" do
    claims = verify!(conn)
    true = claims["namespace"] == ns and claims["resource"] == "blake3:" <> hex
    Agent.update(:fake_previews, &[{action, ns, hex} | &1])

    json(conn, %{
      size: 4321,
      mime: "image/webp",
      refs: 1,
      meta: %{width: 1120, height: 630, preview: String.duplicate("b", 64), thumbhash: "dGh1bWI="}
    })
  end

  defp json(conn, body),
    do: conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(body))

  defp verify!(conn) do
    [token] = get_req_header(conn, "kitsunebi-passport")
    [h, p, s] = String.split(token, ".")

    true =
      :crypto.verify(:eddsa, :none, h <> "." <> p, Base.url_decode64!(s, padding: false), [
        Key.public_key(),
        :ed25519
      ])

    Jason.decode!(Base.url_decode64!(p, padding: false))
  end
end

defmodule KitsulanWeb.Rpc.LinkPreviewFlowTest do
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.RpcHelpers

  alias Kitsulan.{Files, Guilds, Repo}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias KitsulanWeb.Rpc.FakePreviews

  @messages "kitsulan.message.v1.MessageService"

  setup :put_client_ip

  setup do
    {:ok, _} = Agent.start_link(fn -> [] end, name: :fake_previews)
    {:ok, server} = Bandit.start_link(plug: FakePreviews, port: 0, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    previous = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")

    on_exit(fn ->
      Application.put_env(:kitsulan, :files_url, previous)

      for {_, pid, _, _} <- DynamicSupervisor.which_children(Guilds.Supervisor) do
        DynamicSupervisor.terminate_child(Guilds.Supervisor, pid)
      end
    end)
  end

  setup %{conn: conn} do
    {:ok, setup} =
      call(
        conn,
        "kitsulan.instance.v1.InstanceService",
        "SetupInstance",
        %Inst.SetupInstanceRequest{
          setup_code: SetupCode.issue(),
          instance_name: "Нора",
          admin_username: "owner",
          admin_password: "пароль-владельца"
        }
      )

    owner = setup.session.token

    {:ok, %{guild: guild}} =
      call(
        conn,
        "kitsulan.guild.v1.GuildService",
        "CreateGuild",
        %G.CreateGuildRequest{
          name: "Нора",
          initial_channels: [%G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "общий"}]
        },
        token: owner
      )

    {:ok, state} = Guilds.state(guild.guild_id)
    [channel_id] = Map.keys(state.channels)

    {:ok, %{invite: invite}} =
      call(
        conn,
        "kitsulan.guild.v1.GuildService",
        "CreateInvite",
        %G.CreateInviteRequest{guild_id: guild.guild_id},
        token: owner
      )

    {:ok, member} =
      call(conn, "kitsulan.identity.v1.IdentityService", "Register", %Id.RegisterRequest{
        username: "member",
        password: "пароль-участника",
        instance_invite: invite.code
      })

    {:ok,
     %{
       owner: owner,
       member: member.session.token,
       guild_id: guild.guild_id,
       channel_id: channel_id,
       ns: "kitsulan:guild:#{guild.guild_id}"
     }}
  end

  defp calls, do: Agent.get(:fake_previews, &Enum.reverse/1)

  # Ждать фоновые разворачивания превью.
  defp settle do
    for pid <- Task.Supervisor.children(Kitsulan.Messages.Embeds.Tasks) do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, _, _}, 5_000
    end

    :ok
  end

  defp send_text(conn, ctx, content, token \\ nil) do
    {:ok, %{message: message}} =
      call(
        conn,
        @messages,
        "SendMessage",
        %M.SendMessageRequest{channel_id: ctx.channel_id, content: content},
        token: token || ctx.owner
      )

    message
  end

  defp stored(conn, ctx, message_id) do
    {:ok, %{messages: messages, state: state}} =
      call(
        conn,
        @messages,
        "GetHistory",
        %M.GetHistoryRequest{channel_id: ctx.channel_id, limit: 50},
        token: ctx.owner
      )

    {Enum.find(messages, &(&1.message_id == message_id)), state.pts}
  end

  defp edit(conn, ctx, message, content) do
    {:ok, %{applied: true}} =
      call(
        conn,
        @messages,
        "EditMessage",
        %M.EditMessageRequest{
          channel_id: ctx.channel_id,
          message_id: message.message_id,
          content: content
        },
        token: ctx.owner
      )
  end

  defp suppress(conn, ctx, message, suppressed, token) do
    call(
      conn,
      @messages,
      "SuppressEmbeds",
      %M.SuppressEmbedsRequest{
        channel_id: ctx.channel_id,
        message_id: message.message_id,
        suppressed: suppressed
      },
      token: token
    )
  end

  defp releases,
    do:
      Repo.all(from r in "file_releases", select: r.blake3)
      |> Enum.map(&Base.encode16(&1, case: :lower))

  test "links unfurl after sending: a later update with cards and pictures, not an edit",
       %{conn: conn} = ctx do
    {:ok, %{message: message, pts: sent_pts}} =
      call(
        conn,
        @messages,
        "SendMessage",
        %M.SendMessageRequest{
          channel_id: ctx.channel_id,
          content:
            "смотри https://fox.example/page, https://fox.example/none и `https://fox.example/code`"
        },
        token: ctx.owner
      )

    # Ответ отправки — без превью: их кладёт следующее изменение канала.
    assert message.embeds == []
    settle()

    {unfurled, pts} = stored(conn, ctx, message.message_id)
    assert pts == sent_pts + 1
    assert unfurled.edited_at_ms == 0

    assert [
             %M.Embed{
               kind: :EMBED_KIND_ARTICLE,
               url: "https://fox.example/page",
               title: "Лисьи огни",
               description: "О кицунэ",
               site_name: "Лисий сайт",
               color: 0xFF8800,
               image: %M.Attachment{} = image
             }
           ] = unfurled.embeds

    assert image.blake3 == Base.decode16!(FakePreviews.page_image(), case: :lower)

    assert {image.width, image.height, image.mime_type, image.file_name} ==
             {1120, 630, "image/webp", ""}

    assert image.thumbnail_blake3 == Base.decode16!(String.duplicate("b", 64), case: :lower)

    assert Enum.sort(calls()) ==
             Enum.sort([
               {"preview", ctx.ns, "https://fox.example/page"},
               {"preview", ctx.ns, "https://fox.example/none"},
               {"ref", ctx.ns, FakePreviews.page_image()}
             ])
  end

  test "an edit keeps previews of links still there, drops the rest, unfurls only new ones",
       %{conn: conn} = ctx do
    message = send_text(conn, ctx, "https://fox.example/page")
    settle()
    Agent.update(:fake_previews, fn _ -> [] end)

    edit(conn, ctx, message, "https://fox.example/plain и https://fox.example/page")
    settle()
    {edited, _} = stored(conn, ctx, message.message_id)

    assert Enum.map(edited.embeds, & &1.url) == [
             "https://fox.example/plain",
             "https://fox.example/page"
           ]

    assert calls() == [{"preview", ctx.ns, "https://fox.example/plain"}]
    assert releases() == []

    edit(conn, ctx, message, "без ссылок")
    {bare, _} = stored(conn, ctx, message.message_id)
    assert bare.embeds == []
    assert releases() == [FakePreviews.page_image()]
  end

  test "gallery order, per-file refs, edit and release", %{conn: conn} = ctx do
    for n <- [1, 10, 11, 20, 21] do
      url = "https://fox.example/gallery/#{n}"
      message = send_text(conn, ctx, url)
      settle()
      {stored, _} = stored(conn, ctx, message.message_id)
      hashes = for i <- 1..min(20, n), do: <<i::256>>
      assert Enum.map(stored.embeds, & &1.image.blake3) == hashes
      assert hd(stored.embeds).title == "Gallery"
      edit(conn, ctx, message, "https://fox.example/plain " <> url)
      settle()
      {changed, _} = stored(conn, ctx, message.message_id)
      assert Enum.map(tl(changed.embeds), & &1.image.blake3) == hashes
      before = length(releases())
      edit(conn, ctx, message, "removed")
      assert length(releases()) == before + length(hashes)
    end

    assert Enum.count(calls(), &match?({"ref", _, _}, &1)) == 62
  end

  test "a link straight to a picture is a picture card", %{conn: conn} = ctx do
    message = send_text(conn, ctx, "https://fox.example/picture.png")
    settle()
    {unfurled, _} = stored(conn, ctx, message.message_id)

    assert [%M.Embed{kind: :EMBED_KIND_IMAGE, image: %M.Attachment{blake3: picture}}] =
             unfurled.embeds

    assert picture == Base.decode16!(FakePreviews.picture(), case: :lower)
  end

  test "the author and moderators suppress previews; others cannot; back again they unfurl anew",
       %{conn: conn} = ctx do
    message = send_text(conn, ctx, "https://fox.example/page", ctx.member)
    settle()

    owners = send_text(conn, ctx, "https://fox.example/plain")
    settle()

    assert {:error, "permission_denied", _, _} = suppress(conn, ctx, owners, true, ctx.member)

    # Модератор (владелец) убирает превью участника: картинка — в очередь снятия.
    assert {:ok, %{pts: pts, message: %M.Message{embeds: [], embeds_suppressed: true}}} =
             suppress(conn, ctx, message, true, ctx.owner)

    assert pts > 0

    assert {:ok, %{pts: 0, message: %M.Message{embeds_suppressed: true}}} =
             suppress(conn, ctx, message, true, ctx.member)

    {suppressed, _} = stored(conn, ctx, message.message_id)

    assert {suppressed.embeds, suppressed.embeds_suppressed, suppressed.edited_at_ms} ==
             {[], true, 0}

    assert releases() == [FakePreviews.page_image()]

    # Убранные не возвращаются и правкой.
    {:ok, _} =
      call(
        conn,
        @messages,
        "EditMessage",
        %M.EditMessageRequest{
          channel_id: ctx.channel_id,
          message_id: message.message_id,
          content: "https://fox.example/page снова"
        },
        token: ctx.member
      )

    settle()
    assert {%{embeds: []}, _} = stored(conn, ctx, message.message_id)

    assert {:ok, %{pts: _}} = suppress(conn, ctx, message, false, ctx.member)
    settle()
    {back, _} = stored(conn, ctx, message.message_id)
    assert {length(back.embeds), back.embeds_suppressed} == {1, false}
  end

  test "deleting the message releases its preview pictures", %{conn: conn} = ctx do
    message = send_text(conn, ctx, "https://fox.example/page")
    settle()

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: ctx.channel_id, message_ids: [message.message_id]},
        token: ctx.owner
      )

    assert releases() == [FakePreviews.page_image()]
    assert Files.Releaser.drain() == 1
    assert List.last(calls()) == {"unref", ctx.ns, FakePreviews.page_image()}
  end

  test "an edit before the cards arrive wins: stale cards are thrown away, pictures released",
       %{conn: conn} = ctx do
    message = send_text(conn, ctx, "https://fox.example/page")
    settle()
    {%{embeds: [_]}, _} = stored(conn, ctx, message.message_id)
    [db] = Repo.all(from m in Kitsulan.Messages.Message, where: m.id == ^message.message_id)
    [embed] = db.embeds
    fresh = %{"https://fox.example/plain" => Map.put(embed, "url", "https://fox.example/plain")}

    assert {:ok, %{pts: 0}} =
             Kitsulan.Messages.apply_embeds(
               ctx.guild_id,
               ctx.channel_id,
               message.message_id,
               "другой текст",
               fresh
             )

    assert releases() == [FakePreviews.page_image()]
  end

  # Р340: своя короткая ссылка на чужой сайт — карточка цели под адресом короткой; на свой адрес и
  # коды входа — без карточки, узел их не видит.
  test "own short links: the target's card under the short address; own paths and codes — none",
       %{conn: conn} = ctx do
    Kitsulan.Repo.update_all(Kitsulan.Instance.Settings, set: [external_short_links: true])
    Kitsulan.Instance.settings_changed()
    on_exit(fn -> Kitsulan.Instance.settings_changed() end)

    {:ok, owner_id} = owner_id(ctx)
    {:ok, ext, true} = Kitsulan.ShortLinks.create(owner_id, {:url, "https://fox.example/page"})
    {:ok, own, true} = Kitsulan.ShortLinks.create(owner_id, {:path, "/channels/1/2/3"})

    short = "https://localhost/s/#{String.downcase(ext.code)}"

    message =
      send_text(
        conn,
        ctx,
        "#{short} https://localhost/s/#{own.code} https://localhost/d/ABCDEFGHJKMN https://localhost/s/AAAAAAAA"
      )

    settle()
    {unfurled, _} = stored(conn, ctx, message.message_id)

    assert [%M.Embed{url: ^short, title: "Лисьи огни"}] = unfurled.embeds

    assert Enum.sort(calls()) ==
             Enum.sort([
               {"preview", ctx.ns, "https://fox.example/page"},
               {"ref", ctx.ns, FakePreviews.page_image()}
             ])

    # Правка, где короткая ссылка осталась, карточку сохраняет и узел снова не спрашивает.
    Agent.update(:fake_previews, fn _ -> [] end)
    edit(conn, ctx, message, "опять #{short}")
    settle()
    {edited, _} = stored(conn, ctx, message.message_id)
    assert [%M.Embed{url: ^short}] = edited.embeds
    assert calls() == []
  end

  defp owner_id(_ctx) do
    {:ok, Repo.one!(from u in Kitsulan.Identity.User, where: u.username == "owner", select: u.id)}
  end

  test "previews switched off by the instance: links stay links", %{conn: conn} = ctx do
    {:ok, false} = Kitsulan.Admin.set_setting(:cli, "link_previews", "off")
    message = send_text(conn, ctx, "https://fox.example/page")
    settle()
    assert {%{embeds: []}, _} = stored(conn, ctx, message.message_id)
    assert calls() == []
  end

  @tag media_filter: :normal
  test "фоновое превью сохраняет предупреждение при недоступности фильтра", ctx do
    assert {:ok, _} =
             call(
               ctx.conn,
               "kitsulan.guild.v1.GuildService",
               "UpdateGuild",
               %G.UpdateGuildRequest{guild_id: ctx.guild_id, explicit_content_filter: 2},
               token: ctx.owner
             )

    m = send_text(ctx.conn, ctx, "https://fox.example/picture.png")
    settle()
    {stored, _} = stored(ctx.conn, ctx, m.message_id)
    assert [%{image: %{media_check: "unverified", sensitive: true}}] = stored.embeds
    gallery = send_text(ctx.conn, ctx, "https://fox.example/gallery/20")
    settle()
    {result, _} = stored(ctx.conn, ctx, gallery.message_id)
    assert length(result.embeds) == 20

    assert Enum.all?(
             result.embeds,
             &(&1.image.sensitive and &1.image.media_check == "unverified")
           )
  end
end
