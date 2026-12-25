# Поддельный Kitsunebi трекера сообщества (Р357): `.torrent`-файлы и ссылки ядра на рои.
defmodule KitsulanWeb.Rpc.FakeTracker do
  @moduledoc false
  use Plug.Router

  alias Kitsulan.Instance.Key

  @hybrid String.duplicate("7", 64)
  @private String.duplicate("6", 64)

  plug :match
  plug :dispatch

  def hybrid, do: @hybrid
  def private, do: @private
  def v1, do: String.duplicate("a1", 20)
  def v2, do: String.duplicate("b2", 32)

  post "/v1/ns/:ns/blob/:hex/:action" do
    claims = verify!(conn)
    true = claims["namespace"] == ns and claims["action"] == "cas:" <> action

    torrent =
      case hex do
        @hybrid ->
          %{v1: v1(), v2: v2(), private: false, name: "Фильм", size: 7_000, files: 3}

        @private ->
          %{v1: String.duplicate("c3", 20), private: true, name: "Своё", size: 1, files: 1}

        _ ->
          nil
      end

    body =
      if torrent,
        do: %{size: 300, mime: "application/x-bittorrent", refs: 1, meta: %{torrent: torrent}},
        else: %{size: 1234, mime: "image/png", refs: 1, meta: %{}}

    conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(body))
  end

  post "/v1/ns/:ns/tracked/:hex/:action" do
    claims = verify!(conn)
    true = claims["namespace"] == ns and claims["action"] == "cas:track"
    true = claims["resource"] == "btih:" <> hex
    {:ok, body, conn} = read_body(conn)
    swarm = Jason.decode!(body)["swarm"]

    if Agent.get(:fake_tracker, &MapSet.member?(&1.failing, hex)) do
      send_resp(conn, 503, "")
    else
      Agent.update(:fake_tracker, &%{&1 | calls: [{action, ns, hex, swarm} | &1.calls]})
      conn |> put_resp_content_type("application/json") |> send_resp(200, ~s({"refs":1}))
    end
  end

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

defmodule KitsulanWeb.Rpc.TorrentFlowTest do
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.RpcHelpers

  alias Kitsulan.{Guilds, Instance, Repo}
  alias Kitsulan.Files.Releaser
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias KitsulanWeb.Rpc.FakeTracker

  @messages "kitsulan.message.v1.MessageService"
  @magnet_v1 String.duplicate("d4", 20)
  @magnet "magnet:?xt=urn:btih:#{@magnet_v1}&dn=Album"
  @other_v1 String.duplicate("e5", 20)

  setup :put_client_ip

  setup do
    {:ok, _} =
      Agent.start_link(fn -> %{calls: [], failing: MapSet.new()} end, name: :fake_tracker)

    {:ok, server} = Bandit.start_link(plug: FakeTracker, port: 0, startup_log: false)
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

    :ok = quiet_joins(conn, guild.guild_id, owner)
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
       guild_id: guild.guild_id,
       channel_id: channel_id,
       namespace: "kitsulan:guild:#{guild.guild_id}",
       member: member.session.token
     }}
  end

  defp tracker(on) do
    Repo.update_all(Kitsulan.Instance.Settings, set: [torrent_tracker: on])
    Instance.settings_changed()
  end

  defp calls do
    Releaser.drain_tracker()
    Agent.get_and_update(:fake_tracker, &{Enum.reverse(&1.calls), %{&1 | calls: []}})
  end

  defp send_message(conn, ctx, hexes, content, token \\ nil) do
    request = %M.SendMessageRequest{
      channel_id: ctx.channel_id,
      content: content,
      attachments:
        for(
          hex <- hexes,
          do: %M.AttachmentRef{blake3: Base.decode16!(hex, case: :lower), file_name: "x.torrent"}
        )
    }

    {:ok, %{message: message}} =
      call(conn, @messages, "SendMessage", request, token: token || ctx.owner)

    message
  end

  defp history(conn, ctx) do
    {:ok, %{messages: messages}} =
      call(conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: ctx.channel_id},
        token: ctx.member
      )

    messages
  end

  defp bin(hex), do: Base.decode16!(hex, case: :lower)

  test "the tracker is off by default: a .torrent and a magnet stay untracked",
       %{conn: conn} = ctx do
    message = send_message(conn, ctx, [FakeTracker.hybrid()], @magnet)
    assert message.torrents == []
    assert calls() == []
  end

  test "with the tracker on, the owner's .torrent and magnet are tracked by every announce hash",
       %{conn: conn} = ctx do
    tracker(true)
    picture = String.duplicate("a", 64)

    message =
      send_message(
        conn,
        ctx,
        [picture, FakeTracker.hybrid(), FakeTracker.private()],
        "вот #{@magnet} и `magnet:?xt=urn:btih:#{@other_v1}`"
      )

    v1 = FakeTracker.v1()
    v2 = FakeTracker.v2()

    assert [
             %M.TrackedTorrent{
               name: "Фильм",
               size: 7_000,
               file_count: 3,
               attachment_index: 1
             } = file,
             %M.TrackedTorrent{name: "Album", size: 0, attachment_index: nil} = link
           ] = message.torrents

    assert {file.info_hash, file.info_hash_v2} == {bin(v1), bin(v2)}
    assert {link.info_hash, link.info_hash_v2} == {bin(@magnet_v1), ""}
    assert [%M.Message{torrents: [_, _]}] = history(conn, ctx)

    # Гибрид — оба хеша в один рой; приватный и ссылка в коде — нет.
    assert calls() == [
             {"ref", ctx.namespace, v1, v1},
             {"ref", ctx.namespace, String.slice(v2, 0, 40), v1},
             {"ref", ctx.namespace, @magnet_v1, @magnet_v1}
           ]

    {:ok, pass} =
      call(
        conn,
        @messages,
        "GetAttachmentSwarmPass",
        %M.GetAttachmentSwarmPassRequest{channel_id: ctx.channel_id, swarm: link.info_hash},
        token: ctx.member
      )

    file_request = %M.GetAttachmentSwarmPassRequest{
      channel_id: ctx.channel_id,
      swarm: file.info_hash,
      blake3: bin(FakeTracker.hybrid())
    }

    assert {:ok, _} =
             call(conn, @messages, "GetAttachmentSwarmPass", file_request, token: ctx.member)

    assert {:error, _, _, _} =
             call(
               conn,
               @messages,
               "GetAttachmentSwarmPass",
               %{file_request | swarm: link.info_hash},
               token: ctx.member
             )

    assert pass.announce_url ==
             String.replace(
               String.replace_suffix(pass.blob_url, "/blob", ""),
               "/v1/ns/",
               "/announce/v1/ns/"
             ) <>
               "/swarm/#{pass.passport}/announce"
  end

  test "a member without the right shares nothing; with it on @everyone — does",
       %{conn: conn} = ctx do
    tracker(true)
    assert send_message(conn, ctx, [FakeTracker.hybrid()], @magnet, ctx.member).torrents == []
    assert calls() == []

    {:ok, state} = Guilds.state(ctx.guild_id)
    everyone = state.roles[ctx.guild_id]

    {:ok, _} =
      call(
        conn,
        "kitsulan.guild.v1.GuildService",
        "UpdateRole",
        %G.UpdateRoleRequest{
          guild_id: ctx.guild_id,
          role_id: ctx.guild_id,
          permissions: Bitwise.bor(everyone.permissions, Bitwise.bsl(1, 28))
        },
        token: ctx.owner
      )

    assert [_] = send_message(conn, ctx, [], @magnet, ctx.member).torrents
    assert [{"ref", _, @magnet_v1, @magnet_v1}] = calls()
  end

  test "editing the text swaps magnets; deleting the message releases the rest",
       %{conn: conn} = ctx do
    tracker(true)
    message = send_message(conn, ctx, [FakeTracker.hybrid()], @magnet)
    calls()

    {:ok, %{message: edited}} =
      call(
        conn,
        @messages,
        "EditMessage",
        %M.EditMessageRequest{
          channel_id: ctx.channel_id,
          message_id: message.message_id,
          content: "теперь magnet:?xt=urn:btih:#{@other_v1}"
        },
        token: ctx.owner
      )

    assert [%M.TrackedTorrent{attachment_index: 0}, %M.TrackedTorrent{info_hash: other}] =
             edited.torrents

    assert other == bin(@other_v1)

    assert calls() == [
             {"unref", ctx.namespace, @magnet_v1, @magnet_v1},
             {"ref", ctx.namespace, @other_v1, @other_v1}
           ]

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: ctx.channel_id, message_ids: [message.message_id]},
        token: ctx.owner
      )

    v1 = FakeTracker.v1()

    assert Enum.sort(calls()) ==
             Enum.sort([
               {"unref", ctx.namespace, v1, v1},
               {"unref", ctx.namespace, String.slice(FakeTracker.v2(), 0, 40), v1},
               {"unref", ctx.namespace, @other_v1, @other_v1}
             ])
  end

  test "removing the .torrent file releases its swarm; the magnet stays", %{conn: conn} = ctx do
    tracker(true)
    picture = String.duplicate("a", 64)
    message = send_message(conn, ctx, [picture, FakeTracker.hybrid()], @magnet)
    calls()

    {:ok, %{message: rest}} =
      call(
        conn,
        @messages,
        "DeleteAttachment",
        %M.DeleteAttachmentRequest{
          channel_id: ctx.channel_id,
          message_id: message.message_id,
          index: 1,
          blake3: bin(FakeTracker.hybrid())
        },
        token: ctx.owner
      )

    assert [%M.TrackedTorrent{attachment_index: nil, name: "Album"}] = rest.torrents
    v1 = FakeTracker.v1()

    assert calls() == [
             {"unref", ctx.namespace, v1, v1},
             {"unref", ctx.namespace, String.slice(FakeTracker.v2(), 0, 40), v1}
           ]
  end

  test "a forward carries no torrents", %{conn: conn} = ctx do
    tracker(true)
    message = send_message(conn, ctx, [FakeTracker.hybrid()], "")
    calls()

    {:ok, %{message: forwarded}} =
      call(
        conn,
        @messages,
        "SendMessage",
        %M.SendMessageRequest{
          channel_id: ctx.channel_id,
          forward: %M.ForwardRef{channel_id: ctx.channel_id, message_id: message.message_id}
        },
        token: ctx.owner
      )

    assert forwarded.torrents == []
    assert calls() == []
  end

  test "an undelivered operation waits with the later ones of its torrent; others go",
       %{conn: conn} = ctx do
    tracker(true)
    Agent.update(:fake_tracker, &%{&1 | failing: MapSet.new([@magnet_v1])})
    message = send_message(conn, ctx, [], "#{@magnet} magnet:?xt=urn:btih:#{@other_v1}")

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: ctx.channel_id, message_ids: [message.message_id]},
        token: ctx.owner
      )

    assert calls() == [
             {"ref", ctx.namespace, @other_v1, @other_v1},
             {"unref", ctx.namespace, @other_v1, @other_v1}
           ]

    assert Repo.aggregate("tracker_ops", :count) == 2

    Agent.update(:fake_tracker, &%{&1 | failing: MapSet.new()})

    assert calls() == [
             {"ref", ctx.namespace, @magnet_v1, @magnet_v1},
             {"unref", ctx.namespace, @magnet_v1, @magnet_v1}
           ]

    assert Repo.aggregate("tracker_ops", :count) == 0
  end
end
