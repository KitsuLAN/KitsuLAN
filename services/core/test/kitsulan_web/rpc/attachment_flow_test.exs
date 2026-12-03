# Поддельный Kitsunebi: проверяет паспорт ядра и помнит, что у него просили.
defmodule KitsulanWeb.Rpc.FakeKitsunebi do
  @moduledoc false
  use Plug.Router

  alias Kitsulan.Instance.Key

  plug :match
  plug :dispatch

  post "/v1/ns/:ns/blob/:hex/:action" do
    [token] = get_req_header(conn, "kitsunebi-passport")
    claims = verify!(token)
    true = claims["namespace"] == ns and claims["resource"] == "blake3:" <> hex
    true = claims["action"] == "cas:" <> action
    Agent.update(:fake_kitsunebi, &[{action, ns, hex} | &1])

    if hex == String.duplicate("0", 64) do
      send_resp(conn, 404, "")
    else
      body = %{
        size: 1234,
        mime: "image/png",
        refs: 1,
        meta: %{
          width: 640,
          height: 480,
          preview: String.duplicate("b", 64),
          thumbhash: Base.encode64("thumb")
        }
      }

      conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(body))
    end
  end

  defp verify!(token) do
    [h, p, s] = String.split(token, ".")

    true =
      :crypto.verify(:eddsa, :none, h <> "." <> p, Base.url_decode64!(s, padding: false), [
        Key.public_key(),
        :ed25519
      ])

    Jason.decode!(Base.url_decode64!(p, padding: false))
  end
end

defmodule KitsulanWeb.Rpc.AttachmentFlowTest do
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.RpcHelpers

  alias Kitsulan.{Files, Guilds, Repo}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M

  @messages "kitsulan.message.v1.MessageService"
  @preview String.duplicate("b", 64)
  @missing String.duplicate("0", 64)

  setup :put_client_ip

  setup do
    {:ok, _} = Agent.start_link(fn -> [] end, name: :fake_kitsunebi)

    {:ok, server} =
      Bandit.start_link(plug: KitsulanWeb.Rpc.FakeKitsunebi, port: 0, startup_log: false)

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

    {:ok, stranger} =
      call(conn, "kitsulan.identity.v1.IdentityService", "Register", %Id.RegisterRequest{
        username: "stranger",
        password: "пароль-чужака",
        instance_invite: invite.code
      })

    {:ok, _} =
      call(
        conn,
        "kitsulan.guild.v1.GuildService",
        "LeaveGuild",
        %G.LeaveGuildRequest{guild_id: guild.guild_id},
        token: stranger.session.token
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
       owner_id: setup.admin.user_id,
       guild_id: guild.guild_id,
       channel_id: channel_id,
       stranger: stranger.session.token,
       member: member.session.token,
       member_id: member.user.user_id
     }}
  end

  defp claims(passport) do
    [_, payload, _] = String.split(passport, ".")
    Jason.decode!(Base.url_decode64!(payload, padding: false))
  end

  defp calls, do: Agent.get(:fake_kitsunebi, &Enum.reverse/1)

  defp send_with(conn, ctx, hexes, content \\ "", extra \\ []) do
    {token, extra} = Keyword.pop(extra, :token, ctx.owner)
    {channel_id, extra} = Keyword.pop(extra, :channel_id, ctx.channel_id)

    request = %M.SendMessageRequest{
      channel_id: channel_id,
      content: content,
      attachments:
        for(
          hex <- hexes,
          do:
            struct!(
              %M.AttachmentRef{
                blake3: Base.decode16!(hex, case: :lower),
                file_name: "кот/../1.png"
              },
              extra
            )
        )
    }

    call(conn, @messages, "SendMessage", request, token: token)
  end

  defp edit_attachment(conn, message, hex, token, changes) do
    request =
      struct!(
        %M.EditAttachmentRequest{
          channel_id: message.channel_id,
          message_id: message.message_id,
          index: 0,
          blake3: Base.decode16!(hex, case: :lower)
        },
        changes
      )

    call(conn, @messages, "EditAttachment", request, token: token)
  end

  test "an upload passport for the channel namespace with the instance limit",
       %{conn: conn} = ctx do
    {:ok, up} =
      call(
        conn,
        @messages,
        "RequestAttachmentUpload",
        %M.RequestAttachmentUploadRequest{channel_id: ctx.channel_id, size_bytes: 1000},
        token: ctx.owner
      )

    assert up.upload_url =~ ~r{/v1/ns/kitsulan:guild:#{ctx.guild_id}/blob$}

    assert %{"action" => "cas:upload", "max_bytes" => 1000, "namespace" => ns, "iss" => iss} =
             claims(up.passport)

    assert ns == "kitsulan:guild:#{ctx.guild_id}"
    assert iss == Files.issuer()

    # Р219: до 4 ГиБ; больше — отказ.
    assert {:ok, _} =
             call(
               conn,
               @messages,
               "RequestAttachmentUpload",
               %M.RequestAttachmentUploadRequest{
                 channel_id: ctx.channel_id,
                 size_bytes: 60 * 1024 * 1024
               },
               token: ctx.owner
             )

    assert {:error, _, %{code: :ERROR_CODE_LIMIT_EXCEEDED}, _} =
             call(
               conn,
               @messages,
               "RequestAttachmentUpload",
               %M.RequestAttachmentUploadRequest{
                 channel_id: ctx.channel_id,
                 size_bytes: 4 * 1024 * 1024 * 1024 + 1
               },
               token: ctx.owner
             )
  end

  test "the disk is running out: no upload passport, messages still go", %{conn: conn} = ctx do
    previous = Kitsulan.Health.report(:disk)
    on_exit(fn -> Kitsulan.Health.put(:disk, previous) end)
    Kitsulan.Health.put(:disk, %{status: "low", free_bytes: 1, total_bytes: 100})

    assert {:error, "unavailable", %{message: message}, _} =
             call(
               conn,
               @messages,
               "RequestAttachmentUpload",
               %M.RequestAttachmentUploadRequest{channel_id: ctx.channel_id, size_bytes: 1000},
               token: ctx.owner
             )

    assert message =~ "кончается место"
    text = %M.SendMessageRequest{channel_id: ctx.channel_id, content: "без файла"}

    assert {:ok, %{message: %{content: "без файла"}}} =
             call(conn, @messages, "SendMessage", text, token: ctx.owner)
  end

  test "a swarm pass is for the namespace, lasts 30 days and is the same all day; strangers get none",
       %{conn: conn} = ctx do
    request = %M.GetAttachmentSwarmPassRequest{channel_id: ctx.channel_id}
    {:ok, a} = call(conn, @messages, "GetAttachmentSwarmPass", request, token: ctx.owner)
    {:ok, b} = call(conn, @messages, "GetAttachmentSwarmPass", request, token: ctx.owner)
    assert a.passport == b.passport
    assert a.blob_url =~ ~r{/v1/ns/kitsulan:guild:#{ctx.guild_id}/blob$}

    assert %{
             "action" => "cas:swarm",
             "resource" => "*",
             "namespace" => ns,
             "iat" => iat,
             "exp" => exp
           } =
             claims(a.passport)

    assert ns == "kitsulan:guild:#{ctx.guild_id}"
    assert rem(iat, 86_400) == 0 and exp - iat == 30 * 86_400

    assert {:error, _, _, _} =
             call(conn, @messages, "GetAttachmentSwarmPass", request, token: ctx.stranger)
  end

  test "a download ticket is the same within the hour and lasts a day; strangers get none",
       %{conn: conn} = ctx do
    request = %M.GetAttachmentTicketRequest{channel_id: ctx.channel_id}
    {:ok, a} = call(conn, @messages, "GetAttachmentTicket", request, token: ctx.owner)
    {:ok, b} = call(conn, @messages, "GetAttachmentTicket", request, token: ctx.owner)
    assert a.passport == b.passport

    %{"iat" => iat, "exp" => exp, "resource" => "*", "action" => "cas:download"} =
      claims(a.passport)

    assert rem(iat, 3600) == 0 and exp - iat == 86_400

    assert {:error, _, _, _} =
             call(conn, @messages, "GetAttachmentTicket", request, token: ctx.stranger)
  end

  test "a message with attachments: refs in Kitsunebi, its facts in the message, text optional",
       %{conn: conn} = ctx do
    hex = String.duplicate("a", 64)
    {:ok, %{message: message}} = send_with(conn, ctx, [hex])

    assert [%M.Attachment{} = attachment] = message.attachments
    assert attachment.blake3 == Base.decode16!(hex, case: :lower)
    assert {attachment.size_bytes, attachment.mime_type} == {1234, "image/png"}
    assert {attachment.width, attachment.height} == {640, 480}
    assert attachment.thumbnail_blake3 == Base.decode16!(@preview, case: :lower)
    assert attachment.thumbhash == "thumb"
    assert attachment.file_name == "кот_.._1.png"
    assert {attachment.spoiler, attachment.description} == {false, ""}
    assert calls() == [{"ref", "kitsulan:guild:#{ctx.guild_id}", hex}]
  end

  test "a spoiler and a description stay with the attachment; a too long description is refused",
       %{conn: conn} = ctx do
    hex = String.duplicate("e", 64)

    {:ok, %{message: message}} =
      send_with(conn, ctx, [hex], "", spoiler: true, description: "  рыжий кот на крыше  ")

    assert [%M.Attachment{spoiler: true, description: "рыжий кот на крыше"}] =
             message.attachments

    {:ok, %{messages: [stored]}} =
      call(
        conn,
        @messages,
        "GetHistory",
        %M.GetHistoryRequest{channel_id: ctx.channel_id, limit: 1},
        token: ctx.owner
      )

    assert [%M.Attachment{spoiler: true, description: "рыжий кот на крыше"}] = stored.attachments

    assert {:error, "invalid_argument", _, _} =
             send_with(conn, ctx, [hex], "", description: String.duplicate("я", 4097))
  end

  test "after sending the author hides a file under a spoiler and describes it; the text stays unedited",
       %{conn: conn} = ctx do
    hex = String.duplicate("e", 64)
    {:ok, %{message: message}} = send_with(conn, ctx, [hex], "кот")

    {:ok, %{pts: pts, message: changed}} =
      edit_attachment(conn, message, hex, ctx.owner, spoiler: true, description: "  рыжий кот  ")

    assert pts > 0
    assert [%M.Attachment{spoiler: true, description: "рыжий кот"}] = changed.attachments
    assert {changed.content, changed.edited_at_ms} == {"кот", 0}

    # Уже так — успех без изменения; что не задано, остаётся.
    assert {:ok, %{pts: 0}} = edit_attachment(conn, message, hex, ctx.owner, spoiler: true)

    {:ok, %{message: changed}} = edit_attachment(conn, message, hex, ctx.owner, description: "")
    assert [%M.Attachment{spoiler: true, description: ""}] = changed.attachments

    {:ok, %{messages: [stored]}} =
      call(
        conn,
        @messages,
        "GetHistory",
        %M.GetHistoryRequest{channel_id: ctx.channel_id, limit: 1},
        token: ctx.owner
      )

    assert [%M.Attachment{spoiler: true, description: ""}] = stored.attachments
  end

  test "someone else's file — only with manage_messages; the file must be at its place",
       %{conn: conn} = ctx do
    hex = String.duplicate("e", 64)
    {:ok, %{message: owners}} = send_with(conn, ctx, [hex])
    {:ok, %{message: members}} = send_with(conn, ctx, [hex], "", token: ctx.member)

    assert {:error, "permission_denied", _, _} =
             edit_attachment(conn, owners, hex, ctx.member, spoiler: true)

    # Владелец сообщества управляет сообщениями: прячет чужую картинку.
    assert {:ok, %{message: %{attachments: [%M.Attachment{spoiler: true}]}}} =
             edit_attachment(conn, members, hex, ctx.owner, spoiler: true)

    assert {:error, "not_found", _, _} =
             edit_attachment(conn, owners, String.duplicate("f", 64), ctx.owner, spoiler: true)

    assert {:error, "not_found", _, _} =
             edit_attachment(conn, owners, hex, ctx.owner, index: 1, spoiler: true)

    assert {:error, "invalid_argument", _, _} =
             edit_attachment(conn, owners, hex, ctx.owner,
               description: String.duplicate("я", 4097)
             )

    assert {:error, _, _, _} = edit_attachment(conn, owners, hex, ctx.stranger, spoiler: true)
  end

  test "in a direct channel only the author changes the file", %{conn: conn} = ctx do
    {:ok, %{channel: channel}} =
      call(
        conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %Kitsulan.Direct.V1.OpenDirectChannelRequest{user_id: ctx.member_id},
        token: ctx.owner
      )

    hex = String.duplicate("e", 64)

    {:ok, %{message: message}} =
      send_with(conn, ctx, [hex], "", channel_id: channel.channel_id)

    assert {:error, "permission_denied", _, _} =
             edit_attachment(conn, message, hex, ctx.member, spoiler: true)

    assert {:ok, %{pts: pts, message: %{attachments: [%M.Attachment{spoiler: true}]}}} =
             edit_attachment(conn, message, hex, ctx.owner, spoiler: true)

    assert pts > 0
  end

  test "a reply to a message with only files says so, already in the send answer",
       %{conn: conn} = ctx do
    {:ok, %{message: original}} = send_with(conn, ctx, [String.duplicate("f", 64)])

    {:ok, %{message: reply}} =
      call(
        conn,
        @messages,
        "SendMessage",
        %M.SendMessageRequest{
          channel_id: ctx.channel_id,
          content: "что это?",
          reply_to_id: original.message_id
        },
        token: ctx.owner
      )

    assert %M.ReplyPreview{deleted: false, has_attachments: true, content_preview: ""} =
             reply.reply_to
  end

  test "an unknown file fails the message and releases the files already referenced",
       %{conn: conn} = ctx do
    good = String.duplicate("c", 64)
    assert {:error, "invalid_argument", _, _} = send_with(conn, ctx, [good, @missing])

    assert Repo.all(from r in "file_releases", select: r.blake3) == [
             Base.decode16!(good, case: :lower)
           ]

    assert Files.Releaser.drain() == 1
    assert {"unref", _, ^good} = List.last(calls())
  end

  test "deleting the message releases its files through the queue", %{conn: conn} = ctx do
    hex = String.duplicate("d", 64)
    {:ok, %{message: message}} = send_with(conn, ctx, [hex], "с картинкой")

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: ctx.channel_id, message_ids: [message.message_id]},
        token: ctx.owner
      )

    assert Repo.aggregate("file_releases", :count) == 1

    # Плановый проход очереди (у лидера кластера, Р342): узел Kitsunebi задан — снимает (Р343: раньше
    # падал на проверке адреса).
    assert {:noreply, :state} = Files.Releaser.handle_info(:drain, :state)
    assert Repo.aggregate("file_releases", :count) == 0
    assert List.last(calls()) == {"unref", "kitsulan:guild:#{ctx.guild_id}", hex}
  end

  test "without a Kitsunebi address there are no attachments", %{conn: conn} = ctx do
    Application.put_env(:kitsulan, :files_url, "")

    assert {:error, "failed_precondition", _, _} =
             call(
               conn,
               @messages,
               "RequestAttachmentUpload",
               %M.RequestAttachmentUploadRequest{channel_id: ctx.channel_id, size_bytes: 10},
               token: ctx.owner
             )

    {:ok, info} =
      call(
        conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Inst.GetInstanceInfoRequest{}
      )

    assert info.files_url == ""
  end
end
