# Поддельный Kitsunebi для больших файлов: хеш на «f» — файл 60 МиБ, иначе маленький; помнит, что
# у него просили, и есть ли копия на узле.
defmodule KitsulanWeb.Rpc.FakeHolds do
  @moduledoc false
  use Plug.Router

  plug :match
  plug Plug.Parsers, parsers: [:json], json_decoder: Jason
  plug :dispatch

  post "/v1/ns/:ns/blob/:hex/:action" do
    body = if action == "hold", do: conn.body_params, else: nil
    Agent.update(:fake_holds, fn s -> %{s | calls: [{action, ns, hex, body} | s.calls]} end)
    on_node = Agent.get(:fake_holds, & &1.on_node)
    size = if String.starts_with?(hex, "f"), do: 60 * 1024 * 1024, else: 1234

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      200,
      Jason.encode!(%{size: size, mime: "application/zip", refs: 1, meta: %{}, on_node: on_node})
    )
  end
end

defmodule KitsulanWeb.Rpc.LargeFileFlowTest do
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
  @big String.duplicate("f", 64)
  @other_big "f" <> String.duplicate("e", 63)
  @mib 1024 * 1024

  setup :put_client_ip

  setup do
    {:ok, _} = Agent.start_link(fn -> %{calls: [], on_node: true} end, name: :fake_holds)

    {:ok, server} =
      Bandit.start_link(plug: KitsulanWeb.Rpc.FakeHolds, port: 0, startup_log: false)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    previous = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")

    on_exit(fn ->
      Application.put_env(:kitsulan, :files_url, previous)

      for key <- [:large_quota_user_bytes, :large_quota_guild_bytes, :pin_admin_files],
          do: Application.delete_env(:kitsulan, key)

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
       channel_id: channel_id,
       ns: "kitsulan:guild:#{guild.guild_id}"
     }}
  end

  defp holds,
    do:
      Agent.get(:fake_holds, & &1.calls)
      |> Enum.reverse()
      |> Enum.filter(&(elem(&1, 0) == "hold"))

  defp forget_calls, do: Agent.update(:fake_holds, &%{&1 | calls: []})

  defp send_large(conn, ctx, hex, token) do
    call(
      conn,
      @messages,
      "SendMessage",
      %M.SendMessageRequest{
        channel_id: ctx.channel_id,
        attachments: [
          %M.AttachmentRef{blake3: Base.decode16!(hex, case: :lower), file_name: "modpack.zip"}
        ]
      },
      token: token
    )
  end

  defp request_upload(conn, ctx, size, token) do
    call(
      conn,
      @messages,
      "RequestAttachmentUpload",
      %M.RequestAttachmentUploadRequest{channel_id: ctx.channel_id, size_bytes: size},
      token: token
    )
  end

  defp pin(conn, ctx, message, hex, pinned, token) do
    call(
      conn,
      @messages,
      "PinAttachmentToNode",
      %M.PinAttachmentToNodeRequest{
        channel_id: ctx.channel_id,
        message_id: message.message_id,
        blake3: Base.decode16!(hex, case: :lower),
        pinned: pinned
      },
      token: token
    )
  end

  test "a large file gets a term on the node, a small one does not", %{conn: conn} = ctx do
    {:ok, %{message: message}} = send_large(conn, ctx, @big, ctx.member)
    [attachment] = message.attachments
    week = System.system_time(:millisecond) + 7 * 86_400_000
    assert_in_delta attachment.node_until_ms, week, 5_000
    refute attachment.pinned_to_node
    assert [{"hold", ns, @big, %{"until" => until}}] = holds()
    assert ns == ctx.ns and until * 1000 == attachment.node_until_ms

    forget_calls()
    {:ok, %{message: small}} = send_large(conn, ctx, String.duplicate("a", 64), ctx.member)
    assert [%M.Attachment{node_until_ms: 0, pinned_to_node: false}] = small.attachments
    assert holds() == []
  end

  test "the instance admin's large files are pinned on the node, unless switched off",
       %{conn: conn} = ctx do
    {:ok, %{message: message}} = send_large(conn, ctx, @big, ctx.owner)
    assert [%M.Attachment{node_until_ms: 0, pinned_to_node: true}] = message.attachments
    assert [{"hold", _, @big, %{"pin" => true}}] = holds()

    Application.put_env(:kitsulan, :pin_admin_files, false)
    {:ok, %{message: plain}} = send_large(conn, ctx, @other_big, ctx.owner)
    assert [%M.Attachment{pinned_to_node: false, node_until_ms: until}] = plain.attachments
    assert until > 0
  end

  test "quotas count files in their term: the same file again takes no room",
       %{conn: conn} = ctx do
    Application.put_env(:kitsulan, :large_quota_user_bytes, 100 * @mib)
    assert {:ok, _} = send_large(conn, ctx, @big, ctx.member)
    assert {:ok, _} = send_large(conn, ctx, @big, ctx.member)

    assert {:error, "failed_precondition", %{message: text}, _} =
             request_upload(conn, ctx, 60 * @mib, ctx.member)

    assert text =~ "квота больших файлов" and text =~ "освобождаться"

    # Небольшие файлы квота не трогает.
    assert {:ok, _} = request_upload(conn, ctx, 10 * @mib, ctx.member)

    # Отправка сверх квоты — отказ, ссылка на файл снимается.
    assert {:error, "failed_precondition", _, _} = send_large(conn, ctx, @other_big, ctx.member)

    assert Repo.all(from r in "file_releases", select: r.blake3) == [
             Base.decode16!(@other_big, case: :lower)
           ]

    # Квота сообщества — общая для всех его участников.
    Application.put_env(:kitsulan, :large_quota_user_bytes, 1024 * @mib)
    Application.put_env(:kitsulan, :large_quota_guild_bytes, 100 * @mib)

    assert {:error, "failed_precondition", %{message: guild_text}, _} =
             request_upload(conn, ctx, 60 * @mib, ctx.member)

    assert guild_text =~ "файлы сообщества"
  end

  test "the admin pins someone's file: it leaves the quota; unpinned, its term is back",
       %{conn: conn} = ctx do
    Application.put_env(:kitsulan, :large_quota_user_bytes, 100 * @mib)
    {:ok, %{message: message}} = send_large(conn, ctx, @big, ctx.member)
    [%{node_until_ms: term}] = message.attachments

    assert {:error, "failed_precondition", _, _} =
             request_upload(conn, ctx, 60 * @mib, ctx.member)

    assert {:error, _, _, _} = pin(conn, ctx, message, @big, true, ctx.member)

    forget_calls()
    assert {:ok, %{pts: pts, message: pinned}} = pin(conn, ctx, message, @big, true, ctx.owner)
    assert pts > 0
    assert [%M.Attachment{pinned_to_node: true, node_until_ms: ^term}] = pinned.attachments
    assert pinned.edited_at_ms == 0
    assert [{"hold", _, @big, %{"pin" => true}}] = holds()
    assert {:ok, %{pts: 0}} = pin(conn, ctx, message, @big, true, ctx.owner)
    assert {:ok, _} = request_upload(conn, ctx, 60 * @mib, ctx.member)

    assert {:ok, %{message: unpinned}} = pin(conn, ctx, message, @big, false, ctx.owner)
    assert [%M.Attachment{pinned_to_node: false, node_until_ms: ^term}] = unpinned.attachments

    assert {:error, "failed_precondition", _, _} =
             request_upload(conn, ctx, 60 * @mib, ctx.member)
  end

  test "an admin's own file unpinned gets a term; no copy on the node — nothing to pin",
       %{conn: conn} = ctx do
    {:ok, %{message: message}} = send_large(conn, ctx, @big, ctx.owner)
    forget_calls()
    assert {:ok, %{message: unpinned}} = pin(conn, ctx, message, @big, false, ctx.owner)
    assert [%M.Attachment{pinned_to_node: false, node_until_ms: until}] = unpinned.attachments
    assert until > System.system_time(:millisecond)
    assert [{"hold", _, _, %{"pin" => false}}, {"hold", _, _, %{"until" => _}}] = holds()

    Agent.update(:fake_holds, &%{&1 | on_node: false})
    forget_calls()
    assert {:error, "aborted", _, _} = pin(conn, ctx, message, @big, true, ctx.owner)
    assert [{"hold", _, _, %{"pin" => true}}, {"hold", _, _, %{"pin" => false}}] = holds()
  end

  test "deleting a message with a pinned file takes the pin off before the reference",
       %{conn: conn} = ctx do
    {:ok, %{message: message}} = send_large(conn, ctx, @big, ctx.owner)

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: ctx.channel_id, message_ids: [message.message_id]},
        token: ctx.owner
      )

    assert Repo.aggregate("held_files", :count) == 0
    forget_calls()
    assert Files.Releaser.drain() == 1

    assert [{"hold", _, @big, %{"pin" => false}}, {"unref", _, @big, nil}] =
             Agent.get(:fake_holds, & &1.calls) |> Enum.reverse()
  end
end
