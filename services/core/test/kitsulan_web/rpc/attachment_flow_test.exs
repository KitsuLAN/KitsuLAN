# Поддельный Kitsunebi: проверяет паспорт ядра и помнит, что у него просили.
defmodule KitsulanWeb.Rpc.FakeKitsunebi do
  @moduledoc false
  use Plug.Router

  alias Kitsulan.Instance.Key

  plug :match
  plug :dispatch

  post "/v1/ns/:ns/swarm/revoke" do
    [token] = get_req_header(conn, "kitsunebi-passport")

    verified = verify!(token)["verify"] == true

    case verify!(token) do
      %{"action" => "cas:revoke_swarm", "namespace" => ^ns, "epoch" => epoch} when epoch >= 0 ->
        :ok

      %{
        "action" => "cas:swarm_state",
        "namespace" => ^ns,
        "serial" => serial,
        "blocked" => blocked
      } = state
      when serial > 0 and is_boolean(blocked) ->
        Agent.update(:fake_kitsunebi, &[state | &1])
    end

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(%{revoked: true, verified: verified}))
  end

  get "/catalog/search" do
    conn = fetch_query_params(conn)
    ["Bearer private"] = get_req_header(conn, "authorization")
    %{"q" => "кот", "locale" => "ru_RU", "limit" => "24"} = conn.query_params

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(%{gifs: [%{url: "https://img.example/a.gif", title: "Кот"}]}))
  end

  get "/v2/featured" do
    %{"key" => "test-key"} = fetch_query_params(conn).query_params

    item = %{
      id: "1",
      media_formats: %{
        gif: %{url: "https://img.example/b.gif", dims: [160, 120]},
        tinygif: %{url: "https://img.example/s.gif"}
      }
    }

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(%{results: [item]}))
  end

  get "/v1/ns/:ns/blob/:hex" do
    ["Bearer " <> token] = get_req_header(conn, "authorization")
    claims = verify!(token)

    true =
      claims["namespace"] == ns and claims["resource"] == "blake3:" <> hex and
        claims["action"] == "cas:download"

    send_resp(conn, 200, String.duplicate("x", 1234))
  end

  post "/v1/ns/:ns/blob/:hex/:action" do
    [token] = get_req_header(conn, "kitsunebi-passport")
    claims = verify!(token)
    true = claims["namespace"] == ns and claims["resource"] == "blake3:" <> hex
    true = claims["action"] == "cas:" <> action
    # Копия (Р351) — ещё откуда.
    call = if action == "copy", do: {action, ns, hex, claims["from"]}, else: {action, ns, hex}
    Agent.update(:fake_kitsunebi, &[call | &1])

    cond do
      hex == String.duplicate("0", 64) ->
        send_resp(conn, 404, "")

      # Копию узел отпустил: файл только торрентом (Ш6г).
      action == "copy" and hex == String.duplicate("9", 64) ->
        send_resp(conn, 410, "")

      true ->
        body = %{
          size: 1234,
          mime: if(hex == String.duplicate("ab", 32), do: "text/plain", else: "image/png"),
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

  test "личная копия остаётся после удаления источника и доступна только владельцу",
       %{conn: conn} = ctx do
    hex = String.duplicate("c", 64)
    {:ok, %{message: m}} = send_with(conn, ctx, [hex])

    save = %M.SaveMediaRequest{
      channel_id: ctx.channel_id,
      message_id: m.message_id,
      source: {:attachment_index, 0},
      name: " Кот ",
      tags: ["кот", " кот "]
    }

    assert {:error, _, _, _} = call(conn, @messages, "SaveMedia", save, token: ctx.stranger)
    assert {:ok, %{item: item}} = call(conn, @messages, "SaveMedia", save, token: ctx.member)
    assert item.name == "Кот" and item.tags == ["кот"]
    assert item.url =~ hex
    assert {ctx.member_id, 1234} in Files.Holds.top(:user, 10)

    assert {"copy", "kitsulan:saved:#{ctx.member_id}", hex, "kitsulan:guild:#{ctx.guild_id}"} in calls()

    assert {:error, "invalid_argument", _, _} =
             call(conn, @messages, "SaveMedia", save, token: ctx.member)

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: ctx.channel_id, message_ids: [m.message_id]},
        token: ctx.owner
      )

    edit = %M.EditSavedMediaRequest{id: item.id, alt_text: "Описание", replace_tags: true}

    assert {:error, "not_found", _, _} =
             call(conn, @messages, "EditSavedMedia", edit, token: ctx.owner)

    assert {:ok, %{item: %{tags: [], name: "Кот"}}} =
             call(conn, @messages, "EditSavedMedia", edit, token: ctx.member)

    send = %M.SendMessageRequest{channel_id: ctx.channel_id, saved_media_id: item.id}

    assert {:error, "not_found", _, _} =
             call(conn, @messages, "SendMessage", send, token: ctx.owner)

    assert {:ok, %{message: %{attachments: [%{description: "Описание"}]}}} =
             call(conn, @messages, "SendMessage", send, token: ctx.member)

    assert {:ok, _} =
             call(
               conn,
               "kitsulan.guild.v1.GuildService",
               "LeaveGuild",
               %G.LeaveGuildRequest{guild_id: ctx.guild_id},
               token: ctx.member
             )

    assert {:ok, %{items: [%{id: saved_id, url: url}]}} =
             call(conn, @messages, "ListSavedMedia", %M.ListSavedMediaRequest{},
               token: ctx.member
             )

    assert saved_id == item.id
    assert url =~ hex
    passport = URI.decode_query(URI.parse(url).query)["passport"]
    assert claims(passport)["namespace"] == "kitsulan:saved:#{ctx.member_id}"
    assert claims(passport)["resource"] == "blake3:" <> hex

    assert {:ok, _} =
             call(conn, @messages, "DeleteSavedMedia", %M.DeleteSavedMediaRequest{id: item.id},
               token: ctx.member
             )

    assert {:ok, %{items: []}} =
             call(conn, @messages, "ListSavedMedia", %M.ListSavedMediaRequest{},
               token: ctx.member
             )
  end

  test "предел коллекции настраивает только администратор", ctx do
    change = fn token, n ->
      call(
        ctx.conn,
        "kitsulan.instance.v1.InstanceService",
        "UpdateInstanceSettings",
        %Inst.UpdateInstanceSettingsRequest{max_saved_media: n},
        token: token
      )
    end

    assert {:error, "permission_denied", _, _} = change.(ctx.member, 1)
    assert {:error, "invalid_argument", _, _} = change.(ctx.owner, 0)
    assert {:ok, %{max_saved_media: 1}} = change.(ctx.owner, 1)

    {:ok, %{message: m}} =
      send_with(ctx.conn, ctx, [String.duplicate("c", 64), String.duplicate("d", 64)])

    save = fn i ->
      call(
        ctx.conn,
        @messages,
        "SaveMedia",
        %M.SaveMediaRequest{
          channel_id: ctx.channel_id,
          message_id: m.message_id,
          source: {:attachment_index, i},
          name: "Кот"
        },
        token: ctx.member
      )
    end

    assert {:ok, _} = save.(0)
    assert {:error, _, %{reason: :ERROR_REASON_SAVED_MEDIA_LIMIT}, _} = save.(1)
    assert {:ok, _} = change.(ctx.owner, 2)
    assert {:ok, _} = save.(1)
  end

  test "каталог GIF ищет по тегам, скрывает серверные ключи, фильтрует ссылки", ctx do
    previous = Application.get_env(:kitsulan, :gif_sources)
    on_exit(fn -> Application.put_env(:kitsulan, :gif_sources, previous) end)

    items = [
      %{url: "https://example.org/cat.gif", title: "Кот", tags: ["серый"]},
      %{url: "javascript:alert()", title: "серый кот"}
    ]

    config = [
      %{id: "cats", name: "Коты", format: "catalog", items: items},
      %{id: "remote", name: "Remote", url: "http://gifbox:8080", key: "secret"}
    ]

    Application.put_env(:kitsulan, :gif_sources,
      extra: Jason.encode!(config),
      giphy: "public",
      klipy: "private"
    )

    assert {:ok, %{providers: providers}} =
             call(ctx.conn, @messages, "ListGifProviders", %M.ListGifProvidersRequest{},
               token: ctx.member
             )

    assert Enum.map(providers, &{&1.id, &1.client_key}) == [
             {"klipy", ""},
             {"giphy", "public"},
             {"cats", ""},
             {"remote", ""}
           ]

    search = fn id, q ->
      call(ctx.conn, @messages, "SearchGifs", %M.SearchGifsRequest{provider: id, query: q},
        token: ctx.member
      )
    end

    assert {:ok, %{gifs: [%{title: "Кот", preview: "https://example.org/cat.gif"}]}} =
             search.("cats", "СЕРЫЙ кот")

    assert {:ok, %{gifs: []}} = search.("cats", "пёс")
    assert {:error, "invalid_argument", _, _} = search.("giphy", "")
    assert {:error, "invalid_argument", _, _} = search.("https://example.org", "")
  end

  test "свой HTTP-источник и совместимый API v2" do
    previous = Application.get_env(:kitsulan, :gif_sources)
    on_exit(fn -> Application.put_env(:kitsulan, :gif_sources, previous) end)

    config = [
      %{id: "mine", name: "Mine", url: Files.url() <> "/catalog", key: "private"},
      %{
        id: "compatible",
        name: "Compatible",
        format: "tenor",
        url: Files.url() <> "/v2",
        key: "test-key"
      }
    ]

    Application.put_env(:kitsulan, :gif_sources, extra: Jason.encode!(config))

    assert {:ok, [%{title: "Кот", url: "https://img.example/a.gif"}]} =
             Kitsulan.Gifs.search("mine", "кот", "ru-RU")

    assert {:ok, [%{id: "1", width: 160, height: 120, preview: "https://img.example/s.gif"}]} =
             Kitsulan.Gifs.search("compatible", "", "en")
  end

  @tag media_filter: :off
  test "выключенный фильтр сохраняет настройку сообщества и ручные отметки", ctx do
    assert {:ok,
            %{
              guild: %{
                media_filter_mode: "off",
                media_filter_required: false,
                explicit_content_filter: 2
              }
            }} =
             call(
               ctx.conn,
               "kitsulan.guild.v1.GuildService",
               "UpdateGuild",
               %G.UpdateGuildRequest{guild_id: ctx.guild_id, explicit_content_filter: 2},
               token: ctx.owner
             )

    hex = String.duplicate("c", 64)
    {:ok, %{message: m}} = send_with(ctx.conn, ctx, [hex])
    assert [%{media_check: "", sensitive: false}] = m.attachments
    {:ok, %{message: manual}} = send_with(ctx.conn, ctx, [hex], "", sensitive: true)
    assert [%{media_check: "", sensitive: true}] = manual.attachments
  end

  @tag media_filter: :strict
  test "строгий режим требует проверки даже при выключенном фильтре сообщества", ctx do
    assert {:ok,
            %{
              guild: %{
                media_filter_mode: "strict",
                media_filter_required: true,
                explicit_content_filter: 0
              }
            }} =
             call(
               ctx.conn,
               "kitsulan.guild.v1.GuildService",
               "UpdateGuild",
               %G.UpdateGuildRequest{guild_id: ctx.guild_id, explicit_content_filter: 0},
               token: ctx.owner
             )

    {:ok, %{message: m}} = send_with(ctx.conn, ctx, [String.duplicate("c", 64)])
    assert [%{media_check: "unverified", sensitive: true}] = m.attachments
  end

  @tag media_filter: :normal
  test "проверка медиа передаёт только файл и сохраняет предупреждение при отказе", ctx do
    socket = "/tmp/kl-test-#{System.unique_integer([:positive])}.sock"
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ifaddr: {:local, socket}])
    previous = Application.get_env(:kitsulan, :media_socket)
    Application.put_env(:kitsulan, :media_socket, socket)

    on_exit(fn ->
      Application.put_env(:kitsulan, :media_socket, previous)
      File.rm(socket)
    end)

    update = fn mode, token ->
      call(
        ctx.conn,
        "kitsulan.guild.v1.GuildService",
        "UpdateGuild",
        %G.UpdateGuildRequest{guild_id: ctx.guild_id, explicit_content_filter: mode},
        token: token
      )
    end

    assert {:error, "permission_denied", _, _} = update.(2, ctx.member)
    assert {:error, "invalid_argument", _, _} = update.(3, ctx.owner)
    assert {:ok, %{guild: %{explicit_content_filter: 2}}} = update.(2, ctx.owner)

    worker =
      Task.async(fn ->
        for reply <- ["clear", "sensitive", "malformed"] do
          {:ok, sock} = :gen_tcp.accept(listener, 3000)
          {:ok, <<1, 1234::32, data::binary>>} = :gen_tcp.recv(sock, 1239, 3000)
          assert data == String.duplicate("x", 1234)
          :ok = :gen_tcp.send(sock, reply)
          :gen_tcp.close(sock)
        end
      end)

    hashes = for ch <- ["a", "b", "c"], do: String.duplicate(ch, 64)
    assert {:ok, %{message: m}} = send_with(ctx.conn, ctx, hashes, "", token: ctx.member)
    Task.await(worker)
    :gen_tcp.close(listener)

    assert Enum.map(m.attachments, &{&1.media_check, &1.sensitive}) == [
             {"", false},
             {"sensitive", true},
             {"unverified", true}
           ]

    assert {:ok, %{message: failed}} = send_with(ctx.conn, ctx, [hd(hashes)])
    assert [%{media_check: "unverified", sensitive: true}] = failed.attachments

    assert {:ok, %{messages: page}} =
             call(
               ctx.conn,
               @messages,
               "GetHistory",
               %M.GetHistoryRequest{channel_id: ctx.channel_id},
               token: ctx.member
             )

    assert Enum.find(page, &(&1.message_id == m.message_id)).attachments == m.attachments
    assert {:ok, _} = update.(0, ctx.owner)
    assert {:ok, %{message: manual}} = send_with(ctx.conn, ctx, [hd(hashes)], "", sensitive: true)
    assert [%{media_check: "", sensitive: true}] = manual.attachments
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

  test "лимит вложения и квоты проверяются до выдачи паспорта", ctx do
    mib = 1024 * 1024

    set = fn name, n ->
      assert {:ok, _} = Kitsulan.Admin.set_setting(:cli, name, Integer.to_string(n * mib))
    end

    request = fn bytes ->
      call(
        ctx.conn,
        @messages,
        "RequestAttachmentUpload",
        %M.RequestAttachmentUploadRequest{channel_id: ctx.channel_id, size_bytes: bytes},
        token: ctx.member
      )
    end

    set.("large_attachment_bytes", 1)
    set.("max_attachment_bytes", 3)
    set.("large_quota_user_bytes", 1)
    assert {:ok, _} = request.(mib)
    assert {:error, _, %{message: msg}, _} = request.(mib + 1)
    assert msg =~ "ваши файлы"
    set.("large_quota_user_bytes", 4)
    set.("large_quota_guild_bytes", 1)
    assert {:error, _, %{message: msg}, _} = request.(mib + 1)
    assert msg =~ "файлы сообщества"
    set.("large_quota_guild_bytes", 4)
    assert {:ok, _} = request.(3 * mib)
    assert {:error, _, %{code: :ERROR_CODE_LIMIT_EXCEEDED}, _} = request.(3 * mib + 1)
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

  test "a grant follows readable publications across channels until explicitly revoked",
       %{conn: conn} = ctx do
    hex = String.duplicate("d", 64)
    resource = "blake3:" <> hex
    guild = "kitsulan.guild.v1.GuildService"

    {:ok, %{channel: c}} =
      call(
        conn,
        guild,
        "CreateChannel",
        %G.CreateChannelRequest{guild_id: ctx.guild_id, name: "second", kind: :CHANNEL_KIND_TEXT},
        token: ctx.owner
      )

    {:ok, _} = send_with(conn, ctx, [hex])
    {:ok, %{message: m}} = send_with(conn, ctx, [hex], "", channel_id: c.channel_id)

    get = fn channel ->
      {:ok, a} =
        call(
          conn,
          @messages,
          "GetAttachmentSwarmPass",
          %M.GetAttachmentSwarmPassRequest{channel_id: channel, blake3: bin(hex)},
          token: ctx.member
        )

      claims(a.passport)["serial"]
    end

    list = fn ->
      {:ok, %{passes: passes}} =
        call(
          conn,
          @messages,
          "ListSwarmPasses",
          %M.ListSwarmPassesRequest{guild_id: ctx.guild_id},
          token: ctx.member
        )

      passes
    end

    change = fn overwrites ->
      assert {:ok, _} =
               call(
                 conn,
                 guild,
                 "ReplacePermissionOverwrites",
                 %G.ReplacePermissionOverwritesRequest{
                   guild_id: ctx.guild_id,
                   channel_id: ctx.channel_id,
                   overwrites: overwrites
                 },
                 token: ctx.owner
               )

      Files.Swarm.drain()
    end

    deny = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id,
      deny: Kitsulan.Guilds.Permissions.mask([:read_history])
    }

    assert get.(ctx.channel_id) == 1
    assert get.(c.channel_id) == 1
    assert [%{resource: ^resource, web_blocked: false}] = list.()
    assert change.([deny]) == 0

    assert {:ok, _} =
             call(
               conn,
               @messages,
               "DeleteMessages",
               %M.DeleteMessagesRequest{channel_id: c.channel_id, message_ids: [m.message_id]},
               token: ctx.owner
             )

    assert Files.Swarm.drain() == 1
    assert [%{web_blocked: true}] = list.()
    assert %{"blocked" => true, "serial" => 1} = List.last(calls())
    assert change.([]) == 1
    assert [%{web_blocked: false}] = list.()
    assert change.([deny]) == 1
    assert {:ok, _} = send_with(conn, ctx, [hex], "", channel_id: c.channel_id)
    assert Files.Swarm.drain() == 1
    assert %{"blocked" => false, "serial" => 1} = List.last(calls())
    other = String.duplicate("c", 64)
    assert {:ok, _} = send_with(conn, ctx, [other], "", channel_id: c.channel_id)

    assert {:ok, _} =
             call(
               conn,
               @messages,
               "GetAttachmentSwarmPass",
               %M.GetAttachmentSwarmPassRequest{channel_id: c.channel_id, blake3: bin(other)},
               token: ctx.member
             )

    one = %M.RevokeSwarmPassRequest{guild_id: ctx.guild_id, resource: resource}
    assert {:error, _, _, _} = call(conn, @messages, "RevokeSwarmPass", one, token: ctx.stranger)

    assert {:ok, %{pending: false}} =
             call(conn, @messages, "RevokeSwarmPass", one, token: ctx.member)

    assert %{"serial" => 2} = List.last(calls())
    assert change.([]) == 0
    assert [%{resource: "blake3:" <> ^other}] = list.()
    assert get.(c.channel_id) == 2
  end

  test "bulk departure queue and restore replay cross page boundaries" do
    Repo.query!(
      "INSERT INTO swarm_epochs(namespace,user_id,epoch) SELECT 'kitsulan:guild:123',n,1 FROM generate_series(1,101) n"
    )

    {micros, counts} = :timer.tc(fn -> for _ <- 1..11, do: Files.Swarm.drain() end)
    assert counts == List.duplicate(10, 10) ++ [1]
    {restore, verified} = :timer.tc(&Files.Swarm.restore!/0)
    assert verified == 101
    IO.inspect({micros, restore}, label: "K10.3.4 drain_us, replay_us")
    original = Application.get_env(:kitsulan, :files_internal_url)

    try do
      Application.put_env(:kitsulan, :files_internal_url, "http://127.0.0.1:1")
      assert_raise RuntimeError, fn -> Files.Swarm.restore!() end
    after
      Application.put_env(:kitsulan, :files_internal_url, original)
    end
  end

  test "scoped swarm grants, manual revocation and membership deletion", %{conn: conn} = ctx do
    hex = String.duplicate("c", 64)
    assert {:ok, _} = send_with(conn, ctx, [hex])
    request = %M.GetAttachmentSwarmPassRequest{channel_id: ctx.channel_id, blake3: bin(hex)}
    get = fn r, token -> call(conn, @messages, "GetAttachmentSwarmPass", r, token: token) end
    {:ok, a} = get.(request, ctx.member)

    assert %{
             "action" => "cas:swarm4",
             "resource" => "blake3:" <> ^hex,
             "epoch" => 0,
             "permanent" => true
           } = claims(a.passport)

    %{"sub" => sub, "source" => source} = claims(a.passport)
    assert byte_size(sub) == 43 and byte_size(source) == 43 and sub != source
    scope = Map.take(claims(a.passport), ~w(action resource serial))
    ns = claims(a.passport)["namespace"]
    {:ok, first} = Files.swarm_pass(42, ns, scope, 0)
    {:ok, other} = Files.swarm_pass(42, ns <> "2", scope, 0)

    {:ok, second} =
      Files.swarm_pass(
        42,
        ns,
        Map.put(scope, "resource", "blake3:" <> String.duplicate("b", 64)),
        0
      )

    refute claims(first.passport)["sub"] == claims(other.passport)["sub"]
    assert claims(first.passport)["source"] == claims(other.passport)["source"]
    assert claims(first.passport)["sub"] == claims(second.passport)["sub"]
    refute claims(first.passport)["source"] == claims(second.passport)["source"]
    refute Map.has_key?(claims(a.passport), "exp")
    assert a.expires_at_ms == 0
    original = Application.fetch_env!(:kitsulan, :swarm_pass_days)
    on_exit(fn -> Application.put_env(:kitsulan, :swarm_pass_days, original) end)
    Application.put_env(:kitsulan, :swarm_pass_days, 365)
    {:ok, limited} = get.(request, ctx.member)
    assert %{"iat" => iat, "exp" => exp} = claims(limited.passport)
    assert exp - iat == 365 * 86_400
    assert limited.expires_at_ms == exp * 1000
    refute Map.has_key?(claims(limited.passport), "permanent")
    assert {:error, _, _, _} = get.(%{request | blake3: ""}, ctx.member)
    assert {:error, _, _, _} = get.(%{request | blake3: <<0::256>>}, ctx.member)
    assert {:error, _, _, _} = get.(request, ctx.stranger)
    {:ok, read} = get.(%{request | download_only: true}, ctx.member)
    assert %{"action" => "cas:download", "resource" => "blake3:" <> ^hex} = claims(read.passport)
    assert read.announce_url == ""
    assert claims(read.passport)["exp"] - claims(read.passport)["iat"] == 86_400

    revoke = fn id, token ->
      call(
        conn,
        @messages,
        "RevokeSwarmPasses",
        %M.RevokeSwarmPassesRequest{guild_id: ctx.guild_id, user_id: id},
        token: token
      )
    end

    assert {:error, _, _, _} = revoke.(ctx.owner_id, ctx.member)
    assert {:ok, %{pending: false}} = revoke.(0, ctx.member)
    assert {:ok, %{pending: false}} = revoke.(ctx.member_id, ctx.owner)
    {:ok, b} = get.(request, ctx.member)
    assert claims(b.passport)["epoch"] == 2

    assert {:ok, _} = Guilds.ban_member(ctx.guild_id, ctx.owner_id, ctx.member_id, "test")
    assert {:error, _, _, _} = get.(request, ctx.member)

    assert [[3, true]] =
             Repo.query!("SELECT epoch,pending FROM swarm_epochs WHERE user_id=$1", [
               ctx.member_id
             ]).rows

    assert Files.Swarm.drain() == 1
  end

  test "leaving queues revocation and retries an unavailable node", %{conn: conn} = ctx do
    hex = String.duplicate("c", 64)
    assert {:ok, _} = send_with(conn, ctx, [hex])
    request = %M.GetAttachmentSwarmPassRequest{channel_id: ctx.channel_id, blake3: bin(hex)}
    assert {:ok, _} = call(conn, @messages, "GetAttachmentSwarmPass", request, token: ctx.member)
    original = Application.get_env(:kitsulan, :files_internal_url)

    try do
      Application.put_env(:kitsulan, :files_internal_url, "http://127.0.0.1:1")

      assert {:ok, %{pending: true}} =
               call(
                 conn,
                 @messages,
                 "RevokeSwarmPasses",
                 %M.RevokeSwarmPassesRequest{guild_id: ctx.guild_id},
                 token: ctx.member
               )

      assert {:ok, _} =
               Guilds.leave_guild(ctx.guild_id, ctx.member_id, System.system_time(:millisecond))

      assert Files.Swarm.drain() == 0
    after
      Application.put_env(:kitsulan, :files_internal_url, original)
    end

    assert [[2, true]] =
             Repo.query!("SELECT epoch,pending FROM swarm_epochs WHERE user_id=$1", [
               ctx.member_id
             ]).rows

    assert Files.Swarm.drain() == 1
    assert Files.Swarm.drain() == 0
  end

  test "групповые ЛС выдают билет только на доступный файл и отзывают раздачу", ctx do
    id = Kitsulan.Snowflake.next_id()
    Kitsulan.Messages.Stream.insert!(id, :direct)
    Repo.insert_all("direct_groups", [%{id: id, owner_id: ctx.owner_id}])

    Repo.insert_all("direct_group_members", [
      %{channel_id: id, user_id: ctx.owner_id, history_floor: 0}
    ])

    old = String.duplicate("c", 64)
    new = String.duplicate("d", 64)
    {:ok, %{message: before_join}} = send_with(ctx.conn, ctx, [old], "", channel_id: id)

    Repo.insert_all("direct_group_members", [
      %{channel_id: id, user_id: ctx.member_id, history_floor: before_join.message_id + 1}
    ])

    {:ok, _} = send_with(ctx.conn, ctx, [new], "", channel_id: id)

    ticket = fn hex ->
      call(
        ctx.conn,
        @messages,
        "GetAttachmentTicket",
        %M.GetAttachmentTicketRequest{channel_id: id, blake3: bin(hex)},
        token: ctx.member
      )
    end

    swarm = fn hex ->
      call(
        ctx.conn,
        @messages,
        "GetAttachmentSwarmPass",
        %M.GetAttachmentSwarmPassRequest{channel_id: id, blake3: bin(hex)},
        token: ctx.member
      )
    end

    assert {:error, "not_found", _, _} = ticket.(old)
    assert {:error, "not_found", _, _} = swarm.(old)
    assert {:ok, %{passport: pass}} = ticket.(new)
    assert claims(pass)["resource"] == "blake3:" <> new
    assert {:ok, _} = swarm.(new)

    assert {:ok, _} =
             Kitsulan.Direct.Groups.change(ctx.owner_id, id, {:remove_user, ctx.member_id})

    assert {:error, "not_found", _, _} = ticket.(new)

    assert [[1, true]] =
             Repo.query!(
               "SELECT epoch,pending FROM swarm_epochs WHERE namespace=$1 AND user_id=$2",
               [Files.namespace(0, id), ctx.member_id]
             ).rows
  end

  test "дата ограничивает выдачу и продление билета, повторная публикация разрешает файл", ctx do
    old = String.duplicate("c", 64)
    new = String.duplicate("d", 64)
    {:ok, %{message: a}} = send_with(ctx.conn, ctx, [old])
    Process.sleep(5)
    {:ok, %{message: b}} = send_with(ctx.conn, ctx, [new])
    guilds = "kitsulan.guild.v1.GuildService"

    update = %G.UpdateGuildRequest{
      guild_id: ctx.guild_id,
      message_history_cutoff_ms: Kitsulan.Snowflake.parse(b.message_id).unix_ms
    }

    assert {:ok, _} = call(ctx.conn, guilds, "UpdateGuild", update, token: ctx.owner)

    deny = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.channel_id,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        deny: Kitsulan.Guilds.Permissions.mask([:read_history])
      }
    }

    assert {:ok, _} = call(ctx.conn, guilds, "SetPermissionOverwrite", deny, token: ctx.owner)

    get = fn hex, id ->
      r = %M.GetAttachmentTicketRequest{
        channel_id: ctx.channel_id,
        blake3: Base.decode16!(hex, case: :lower),
        message_id: id
      }

      call(ctx.conn, @messages, "GetAttachmentTicket", r, token: ctx.member)
    end

    assert {:error, "not_found", _, _} = get.(old, 0)
    assert {:error, "not_found", _, _} = get.(old, a.message_id)
    assert {:ok, _} = get.(new, b.message_id)
    assert {:ok, _} = get.(new, 0)
    {:ok, _} = send_with(ctx.conn, ctx, [old])
    assert {:ok, _} = get.(old, 0)
    assert {:error, "not_found", _, _} = get.(old, a.message_id)
  end

  test "guild tickets require a published hash and are limited to that file",
       %{conn: conn} = ctx do
    request = %M.GetAttachmentTicketRequest{channel_id: ctx.channel_id}

    assert {:error, _, _, _} =
             call(conn, @messages, "GetAttachmentTicket", request, token: ctx.owner)

    hex = String.duplicate("c", 64)
    request = %{request | blake3: Base.decode16!(hex, case: :lower)}

    assert {:error, "not_found", _, _} =
             call(conn, @messages, "GetAttachmentTicket", request, token: ctx.owner)

    {:ok, %{message: m}} = send_with(conn, ctx, [hex])

    assert {:error, "not_found", _, _} =
             call(
               conn,
               @messages,
               "GetAttachmentTicket",
               %{request | message_id: m.message_id + 1},
               token: ctx.owner
             )

    {:ok, a} = call(conn, @messages, "GetAttachmentTicket", request, token: ctx.owner)
    {:ok, b} = call(conn, @messages, "GetAttachmentTicket", request, token: ctx.owner)
    assert a.passport == b.passport

    %{"iat" => iat, "exp" => exp, "resource" => "blake3:" <> ^hex, "action" => "cas:download"} =
      claims(a.passport)

    assert rem(iat, 60) == 0 and exp - iat == 7200

    assert {:error, _, _, _} =
             call(conn, @messages, "GetAttachmentTicket", request, token: ctx.stranger)
  end

  test "бот отвечает на медиапост, файл из первого сообщения через API бота не выдаётся", ctx do
    {:ok, %{channel: ch}} =
      call(
        ctx.conn,
        "kitsulan.guild.v1.GuildService",
        "CreateChannel",
        %G.CreateChannelRequest{
          guild_id: ctx.guild_id,
          name: "gallery",
          kind: :CHANNEL_KIND_MEDIA
        },
        token: ctx.owner
      )

    post = %M.CreateForumPostRequest{
      channel_id: ch.channel_id,
      name: "picture",
      attachments: [%M.AttachmentRef{blake3: :binary.copy(<<170>>, 32), file_name: "test.png"}]
    }

    {:ok, %{message: msg}} = call(ctx.conn, @messages, "CreateForumPost", post, token: ctx.member)
    {:ok, app} = Kitsulan.DeveloperApplications.create(ctx.owner_id, "Test bot")

    {:ok, token} =
      Kitsulan.Bots.manage(ctx.owner_id, %Id.ManageApplicationBotRequest{
        action: :BOT_ACTION_CREATE,
        application_id: app.id
      })

    {:ok, bot} = Kitsulan.Bots.authenticate(token)

    {:ok, :ok} =
      Kitsulan.Bots.guild(ctx.owner_id, :install, %Id.InstallGuildBotRequest{
        guild_id: ctx.guild_id,
        application_id: app.id,
        bot_id: bot,
        use_role: true
      })

    request = fn method, path, body ->
      build_conn()
      |> put_req_header("authorization", "Bot " <> token)
      |> put_req_header("content-type", "application/json")
      |> dispatch(@endpoint, method, "/api/v10/channels/" <> path, Jason.encode!(body))
      |> json_response(200)
    end

    assert %{"type" => 16} = request.(:get, to_string(ch.channel_id), %{})
    path = "#{msg.channel_id}/messages"
    assert [%{"attachments" => []}] = request.(:get, path, %{})
    assert %{"content" => "nice"} = request.(:post, path, %{content: "nice"})
  end

  test "медиапост сохраняет файл с подписью, при отказе освобождает ссылку", ctx do
    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      name: "Кадры",
      kind: :CHANNEL_KIND_MEDIA
    }

    {:ok, %{channel: c}} =
      call(ctx.conn, "kitsulan.guild.v1.GuildService", "CreateChannel", create, token: ctx.owner)

    hex = String.duplicate("c", 64)

    file = %M.AttachmentRef{
      blake3: Base.decode16!(hex, case: :lower),
      file_name: "raid.png",
      spoiler: true,
      description: "Босс"
    }

    post = %M.CreateForumPostRequest{channel_id: c.channel_id, name: "Рейд", attachments: [file]}
    opts = [token: ctx.member, headers: [{"idempotency-key", "forum-media-retry-123"}]]
    {:ok, %{message: msg}} = call(ctx.conn, @messages, "CreateForumPost", post, opts)
    assert {:ok, %{message: ^msg}} = call(ctx.conn, @messages, "CreateForumPost", post, opts)
    assert [%{mime_type: "image/png", description: "Босс", spoiler: true}] = msg.attachments
    assert calls() == [{"ref", "kitsulan:guild:#{ctx.guild_id}", hex}]

    assert {:error, "invalid_argument", _, _} =
             call(ctx.conn, @messages, "CreateForumPost", %{post | applied_tags: [999]},
               token: ctx.member
             )

    assert Files.Releaser.drain() == 1
    assert {"unref", _, ^hex} = List.last(calls())
  end

  test "медиаканал проверяет право прикрепить файл и MIME от узла, а не расширение", ctx do
    deny = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id,
      deny: Kitsulan.Guilds.Permissions.mask([:attach_files])
    }

    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      name: "Галерея",
      kind: :CHANNEL_KIND_MEDIA,
      overwrites: [deny]
    }

    {:ok, %{channel: c}} =
      call(ctx.conn, "kitsulan.guild.v1.GuildService", "CreateChannel", create, token: ctx.owner)

    file = %M.AttachmentRef{blake3: :binary.copy(<<171>>, 32), file_name: "test.png"}
    post = %M.CreateForumPostRequest{channel_id: c.channel_id, name: "Кадр", attachments: [file]}

    assert {:error, "permission_denied", _, _} =
             call(ctx.conn, @messages, "CreateForumPost", post, token: ctx.member)

    assert calls() == []

    assert {:error, "invalid_argument", _, _} =
             call(ctx.conn, @messages, "CreateForumPost", post, token: ctx.owner)

    assert Files.Releaser.drain() == 1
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

  # --- Пересылка (Р351) ---

  defp forward(conn, ctx, channel_id, message, extra \\ []) do
    {token, extra} = Keyword.pop(extra, :token, ctx.owner)
    {own, choice} = Keyword.split(extra, [:content, :reply_to_id])

    request =
      struct!(
        %M.SendMessageRequest{
          channel_id: channel_id,
          forward:
            struct!(
              %M.ForwardRef{channel_id: message.channel_id, message_id: message.message_id},
              choice
            )
        },
        own
      )

    call(conn, @messages, "SendMessage", request, token: token)
  end

  test "отметка уведомлений не меняет фильтр файла и наследуется при пересылке медиа", ctx do
    dm = direct_channel(ctx.conn, ctx)
    hash = Base.decode16!(String.duplicate("d", 64), case: :lower)

    assert {:ok, %{message: m}} =
             call(
               ctx.conn,
               @messages,
               "SendMessage",
               %M.SendMessageRequest{
                 channel_id: dm,
                 content: "Не показывать",
                 notification_nsfw: true,
                 attachments: [%M.AttachmentRef{blake3: hash, file_name: "sample.png"}]
               },
               token: ctx.owner
             )

    assert m.notification_nsfw
    assert [%{sensitive: false}] = m.attachments
    assert {:ok, %{message: copy}} = forward(ctx.conn, ctx, dm, m, attachment_indices: [0])
    assert copy.notification_nsfw
    assert [%{sensitive: false}] = copy.forward.attachments
  end

  test "closing a DM keeps its history, deleting the last post suspends the web seed",
       %{conn: conn} = ctx do
    dm = direct_channel(conn, ctx)
    hex = String.duplicate("d", 64)
    {:ok, %{message: m}} = send_with(conn, ctx, [hex], "", channel_id: dm)

    assert {:ok, _} =
             call(
               conn,
               @messages,
               "GetAttachmentSwarmPass",
               %M.GetAttachmentSwarmPassRequest{channel_id: dm, blake3: bin(hex)},
               token: ctx.member
             )

    assert {:ok, _} =
             call(
               conn,
               "kitsulan.direct.v1.DirectService",
               "CloseDirectChannel",
               %Kitsulan.Direct.V1.CloseDirectChannelRequest{channel_id: dm},
               token: ctx.member
             )

    assert Files.Swarm.drain() == 0

    assert {:ok, _} =
             call(
               conn,
               @messages,
               "DeleteMessages",
               %M.DeleteMessagesRequest{channel_id: dm, message_ids: [m.message_id]},
               token: ctx.owner
             )

    assert Files.Swarm.drain() == 1
    assert %{"blocked" => true} = List.last(calls())
    assert {:ok, _} = send_with(conn, ctx, [hex], "", channel_id: dm)
    assert Files.Swarm.drain() == 1
    assert %{"blocked" => false} = List.last(calls())
  end

  test "a DM participant revokes only their own passes", %{conn: conn} = ctx do
    dm = direct_channel(conn, ctx)
    request = %M.RevokeSwarmPassesRequest{channel_id: dm}

    assert {:ok, %{pending: false}} =
             call(conn, @messages, "RevokeSwarmPasses", request, token: ctx.owner)

    assert {:error, _, _, _} =
             call(conn, @messages, "RevokeSwarmPasses", %{request | user_id: ctx.member_id},
               token: ctx.owner
             )

    assert {:error, _, _, _} =
             call(conn, @messages, "RevokeSwarmPasses", request, token: ctx.stranger)
  end

  defp direct_channel(conn, ctx) do
    {:ok, %{channel: channel}} =
      call(
        conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %Kitsulan.Direct.V1.OpenDirectChannelRequest{user_id: ctx.member_id},
        token: ctx.owner
      )

    channel.channel_id
  end

  defp bin(hex), do: Base.decode16!(hex, case: :lower)

  test "a forward into a direct channel: a snapshot of the message, its files copied there",
       %{conn: conn} = ctx do
    hex = String.duplicate("a", 64)
    {:ok, %{message: original}} = send_with(conn, ctx, [hex], "смотри, <@#{ctx.member_id}>")
    dm = direct_channel(conn, ctx)

    {:ok, %{message: forwarded}} = forward(conn, ctx, dm, original)

    assert {forwarded.content, forwarded.attachments, forwarded.mention_user_ids} == {"", [], []}
    snapshot = forwarded.forward

    assert {snapshot.guild_id, snapshot.channel_id, snapshot.message_id} ==
             {ctx.guild_id, ctx.channel_id, original.message_id}

    assert {snapshot.content, snapshot.mention_user_ids} == {original.content, [ctx.member_id]}
    assert snapshot.created_at_ms > 0 and snapshot.edited_at_ms == 0
    assert [%M.Attachment{file_name: "кот_.._1.png"} = file] = snapshot.attachments
    assert file.blake3 == bin(hex)

    assert List.last(calls()) ==
             {"copy", "kitsulan:direct:#{dm}", hex, "kitsulan:guild:#{ctx.guild_id}"}

    # Правка исходного снимок не меняет; саму пересылку не правят — ни текст, ни вложения.
    {:ok, _} =
      call(
        conn,
        @messages,
        "EditMessage",
        %M.EditMessageRequest{
          channel_id: ctx.channel_id,
          message_id: original.message_id,
          content: "другое"
        },
        token: ctx.owner
      )

    {:ok, history} =
      call(conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: dm}, token: ctx.member)

    assert [%M.Message{forward: %M.ForwardedMessage{content: "смотри, " <> _}}] =
             history.messages

    assert {:error, "permission_denied", _, _} =
             call(
               conn,
               @messages,
               "EditMessage",
               %M.EditMessageRequest{
                 channel_id: dm,
                 message_id: forwarded.message_id,
                 content: "текст"
               },
               token: ctx.owner
             )

    assert {:error, "permission_denied", _, _} =
             edit_attachment(conn, forwarded, hex, ctx.owner, spoiler: true)
  end

  test "a forward within the community refs the same file; mentions in the snapshot notify nobody",
       %{conn: conn} = ctx do
    hex = String.duplicate("c", 64)
    {:ok, %{message: original}} = send_with(conn, ctx, [hex], "<@#{ctx.member_id}> глянь")

    mentions = fn ->
      Repo.one(
        from r in "read_states",
          where: r.user_id == ^ctx.member_id and r.channel_id == ^ctx.channel_id,
          select: r.mention_count
      )
    end

    assert mentions.() == 1

    {:ok, %{message: forwarded}} = forward(conn, ctx, ctx.channel_id, original)

    assert forwarded.forward.mention_user_ids == [ctx.member_id]
    assert mentions.() == 1
    assert List.last(calls()) == {"ref", "kitsulan:guild:#{ctx.guild_id}", hex}
  end

  test "a forward of a forward carries the first snapshot and points at the forward",
       %{conn: conn} = ctx do
    hex = String.duplicate("d", 64)
    {:ok, %{message: original}} = send_with(conn, ctx, [hex], "первое")
    dm = direct_channel(conn, ctx)
    {:ok, %{message: first}} = forward(conn, ctx, dm, original)

    {:ok, %{message: second}} = forward(conn, ctx, ctx.channel_id, first)

    assert {second.forward.guild_id, second.forward.channel_id, second.forward.message_id} ==
             {0, dm, first.message_id}

    assert {second.forward.content, second.forward.created_at_ms} ==
             {"первое", first.forward.created_at_ms}

    assert [%M.Attachment{}] = second.forward.attachments

    assert List.last(calls()) ==
             {"copy", "kitsulan:guild:#{ctx.guild_id}", hex, "kitsulan:direct:#{dm}"}
  end

  test "a media forward takes only the chosen file and no text; an unknown choice is refused",
       %{conn: conn} = ctx do
    [one, two] = [String.duplicate("d", 64), String.duplicate("e", 64)]
    {:ok, %{message: original}} = send_with(conn, ctx, [one, two], "два файла")

    {:ok, %{message: forwarded}} =
      forward(conn, ctx, ctx.channel_id, original, attachment_indices: [1])

    assert forwarded.forward.content == ""
    assert [%M.Attachment{blake3: blake3}] = forwarded.forward.attachments
    assert blake3 == bin(two)

    assert {:error, "invalid_argument", _, _} =
             forward(conn, ctx, ctx.channel_id, original, attachment_indices: [2])

    assert {:error, "invalid_argument", _, _} =
             forward(conn, ctx, ctx.channel_id, original, embed_urls: ["https://example.org"])
  end

  defp filter_dm(conn, token, fields) do
    call(
      conn,
      "kitsulan.settings.v1.SettingsService",
      "SetUserSettings",
      struct!(Kitsulan.Settings.V1.SetUserSettingsRequest, fields),
      token: token
    )
  end

  test "either side can block marked DMs independently of spoilers and friendship changes",
       %{conn: conn} = ctx do
    dm = direct_channel(conn, ctx)
    hex = String.duplicate("e", 64)

    send_marked = fn ->
      send_with(conn, ctx, [hex], "", channel_id: dm, sensitive: true, spoiler: true)
    end

    assert {:ok, %{message: %{attachments: [%{sensitive: false, spoiler: true}]}}} =
             send_with(conn, ctx, [hex], "", channel_id: dm, spoiler: true)

    assert {:error, "permission_denied", _, _} = send_marked.()
    assert {:ok, _} = filter_dm(conn, ctx.owner, non_friend_dm_filter: :DM_MEDIA_FILTER_SHOW)
    assert {:error, "permission_denied", _, _} = send_marked.()
    assert {:ok, _} = filter_dm(conn, ctx.member, non_friend_dm_filter: :DM_MEDIA_FILTER_BLUR)
    assert {:ok, %{message: %{attachments: [%{sensitive: true, spoiler: true}]}}} = send_marked.()
    assert {:ok, _} = filter_dm(conn, ctx.owner, non_friend_dm_filter: :DM_MEDIA_FILTER_BLOCK)
    assert {:error, "permission_denied", _, _} = send_marked.()

    for {a, b} <- [{ctx.owner_id, ctx.member_id}, {ctx.member_id, ctx.owner_id}] do
      Kitsulan.Relationships.Friends.change(a, {:user_id, b}, {:request, true})
    end

    assert {:ok, _} = send_marked.()
    assert {:ok, _} = filter_dm(conn, ctx.member, friend_dm_filter: :DM_MEDIA_FILTER_BLOCK)
    assert {:error, "permission_denied", _, _} = send_marked.()
  end

  test "18+ marks whole and selected forwards into DMs and keeps the mark on relay",
       %{conn: conn} = ctx do
    {:ok, %{message: original}} = send_with(conn, ctx, [String.duplicate("e", 64)], "текст")
    dm = direct_channel(conn, ctx)

    Repo.update_all(from(c in Kitsulan.Guilds.Channel, where: c.id == ^ctx.channel_id),
      set: [nsfw: true]
    )

    assert {:error, "permission_denied", _, _} = forward(conn, ctx, dm, original)

    for token <- [ctx.owner, ctx.member] do
      assert {:ok, _} = filter_dm(conn, token, non_friend_dm_filter: :DM_MEDIA_FILTER_BLUR)
    end

    for extra <- [[], [attachment_indices: [0]]] do
      assert {:ok, %{message: copy}} = forward(conn, ctx, dm, original, extra)
      assert [%{sensitive: true}] = copy.forward.attachments
      assert {:ok, %{message: relay}} = forward(conn, ctx, dm, copy)
      assert [%{sensitive: true}] = relay.forward.attachments
    end

    {:ok, %{message: copy}} = forward(conn, ctx, dm, original)

    Repo.update_all(from(c in Kitsulan.Guilds.Channel, where: c.id == ^ctx.channel_id),
      set: [nsfw: false]
    )

    assert {:error, "permission_denied", _, _} = forward(conn, ctx, ctx.channel_id, copy)

    save = %M.SaveMediaRequest{
      channel_id: dm,
      message_id: copy.message_id,
      source: {:attachment_index, 0},
      name: "Копия"
    }

    assert {:ok, %{item: saved}} = call(conn, @messages, "SaveMedia", save, token: ctx.member)
    assert saved.file.sensitive

    assert {:error, "permission_denied", _, _} =
             call(
               conn,
               @messages,
               "SendMessage",
               %M.SendMessageRequest{channel_id: ctx.channel_id, saved_media_id: saved.id},
               token: ctx.member
             )
  end

  test "a forward has no text of its own; strangers forward nothing; text from 18+ can go to DMs",
       %{conn: conn} = ctx do
    {:ok, %{message: original}} = send_with(conn, ctx, [], "текст")

    assert {:error, "invalid_argument", _, _} =
             forward(conn, ctx, ctx.channel_id, original, content: "и комментарий")

    assert {:error, "not_found", _, _} =
             forward(conn, ctx, ctx.channel_id, original, token: ctx.stranger)

    Repo.update_all(from(c in Kitsulan.Guilds.Channel, where: c.id == ^ctx.channel_id),
      set: [nsfw: true]
    )

    dm = direct_channel(conn, ctx)
    assert {:ok, %{message: %{forward: %{content: "текст"}}}} = forward(conn, ctx, dm, original)
    assert {:ok, _} = forward(conn, ctx, ctx.channel_id, original)
  end

  test "a file only in the torrent swarm is not forwarded; the copies already made are released",
       %{conn: conn} = ctx do
    [good, gone] = [String.duplicate("c", 64), String.duplicate("9", 64)]
    {:ok, %{message: original}} = send_with(conn, ctx, [good, gone])
    dm = direct_channel(conn, ctx)

    assert {:error, "failed_precondition", _, _} = forward(conn, ctx, dm, original)

    assert Repo.all(
             from r in "file_releases",
               where: r.namespace == ^"kitsulan:direct:#{dm}",
               select: r.blake3
           ) == [bin(good)]
  end

  test "deleting a forward releases its copied files and the pictures of its link previews",
       %{conn: conn} = ctx do
    [hex, image] = [String.duplicate("a", 64), String.duplicate("f", 64)]
    {:ok, %{message: original}} = send_with(conn, ctx, [hex], "с превью")
    {:ok, stored} = Kitsulan.Messages.Store.fetch(ctx.channel_id, original.message_id)

    preview = %{
      "url" => "https://example.org",
      "kind" => "article",
      "title" => "Пример",
      "description" => "",
      "site_name" => "",
      "color" => nil,
      "image" => %{
        "ns" => "kitsulan:guild:#{ctx.guild_id}",
        "blake3" => image,
        "size" => 10,
        "mime" => "image/webp",
        "width" => 1200,
        "height" => 630,
        "thumbnail" => "",
        "thumbhash" => ""
      }
    }

    {:ok, _} =
      Repo.transaction(fn -> Kitsulan.Messages.Store.set_embeds!(stored, [preview], false) end)

    dm = direct_channel(conn, ctx)

    Repo.update_all(from(c in Kitsulan.Guilds.Channel, where: c.id == ^ctx.channel_id),
      set: [nsfw: true]
    )

    assert {:error, "permission_denied", _, _} =
             forward(conn, ctx, dm, original, embed_urls: [preview["url"]])

    for token <- [ctx.owner, ctx.member] do
      assert {:ok, _} = filter_dm(conn, token, non_friend_dm_filter: :DM_MEDIA_FILTER_BLUR)
    end

    {:ok, %{message: forwarded}} = forward(conn, ctx, dm, original)

    assert [%M.Embed{title: "Пример", image: %M.Attachment{blake3: blake3, sensitive: true}}] =
             forwarded.forward.embeds

    assert blake3 == bin(image)
    assert {"copy", "kitsulan:direct:" <> _, ^image, _} = List.last(calls())

    Repo.delete_all("file_releases")

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: dm, message_ids: [forwarded.message_id]},
        token: ctx.owner
      )

    assert Enum.sort(Repo.all(from r in "file_releases", select: {r.namespace, r.blake3})) ==
             Enum.sort([
               {"kitsulan:direct:#{dm}", bin(hex)},
               {"kitsulan:direct:#{dm}", bin(image)}
             ])
  end

  test "a reply to a forward quotes its snapshot; search finds the snapshot text",
       %{conn: conn} = ctx do
    {:ok, %{message: original}} = send_with(conn, ctx, [], "лисица прыгает")
    {:ok, %{message: forwarded}} = forward(conn, ctx, ctx.channel_id, original)

    {:ok, %{message: reply}} =
      call(
        conn,
        @messages,
        "SendMessage",
        %M.SendMessageRequest{
          channel_id: ctx.channel_id,
          content: "ответ",
          reply_to_id: forwarded.message_id
        },
        token: ctx.owner
      )

    assert reply.reply_to.content_preview == "лисица прыгает"

    {:ok, found} =
      call(
        conn,
        @messages,
        "SearchMessages",
        %M.SearchMessagesRequest{channel_ids: [ctx.channel_id], text: "лисица"},
        token: ctx.owner
      )

    assert Enum.sort(Enum.map(found.messages, & &1.message_id)) ==
             Enum.sort([original.message_id, forwarded.message_id])
  end

  # --- Убрать вложение и правка без текста (Р352) ---

  defp delete_attachment(conn, message, index, hex, token) do
    call(
      conn,
      @messages,
      "DeleteAttachment",
      %M.DeleteAttachmentRequest{
        channel_id: message.channel_id,
        message_id: message.message_id,
        index: index,
        blake3: bin(hex)
      },
      token: token
    )
  end

  defp search_flags(message) do
    Repo.one(
      from m in "messages",
        where: m.channel_id == ^message.channel_id and m.id == ^message.message_id,
        select: {m.has_file, m.has_image}
    )
  end

  test "the author removes a file: the message is edited, later files move up, the file is released",
       %{conn: conn} = ctx do
    [one, two, three] = for c <- ~w(a b c), do: String.duplicate(c, 64)
    {:ok, %{message: original}} = send_with(conn, ctx, [one, two, three], "три файла")

    assert {:error, "permission_denied", _, _} =
             delete_attachment(conn, original, 1, two, ctx.member)

    {:ok, %{pts: pts, deleted: false, message: message}} =
      delete_attachment(conn, original, 1, two, ctx.owner)

    assert pts > 0
    assert Enum.map(message.attachments, & &1.blake3) == [bin(one), bin(three)]
    assert message.edited_at_ms > 0 and message.content == "три файла"

    # На этом месте теперь другой файл; ссылка на убранный — в очереди снятия.
    assert {:error, "not_found", _, _} = delete_attachment(conn, original, 1, two, ctx.owner)

    assert Repo.all(from r in "file_releases", select: r.blake3) == [bin(two)]

    {:ok, history} =
      call(
        conn,
        @messages,
        "GetHistory",
        %M.GetHistoryRequest{channel_id: ctx.channel_id},
        token: ctx.member
      )

    assert [%M.Message{attachments: [_, _]}] = history.messages
    assert search_flags(original) == {true, true}

    {:ok, _} = delete_attachment(conn, original, 1, three, ctx.owner)
    {:ok, %{deleted: false, message: rest}} = delete_attachment(conn, original, 0, one, ctx.owner)

    # Текст остался — сообщение тоже; признаков файла у него больше нет.
    assert {rest.attachments, rest.content} == {[], "три файла"}
    assert search_flags(original) == {false, false}
  end

  test "removing the last file of a message without text deletes the message",
       %{conn: conn} = ctx do
    hex = String.duplicate("d", 64)
    {:ok, %{message: original}} = send_with(conn, ctx, [hex])

    assert {:ok, %{deleted: true, message: nil, pts: pts}} =
             delete_attachment(conn, original, 0, hex, ctx.owner)

    assert pts > 0
    assert {:error, _} = Kitsulan.Messages.Store.fetch(ctx.channel_id, original.message_id)
    assert Repo.all(from r in "file_releases", select: r.blake3) == [bin(hex)]
  end

  test "the text of a message with files can be erased; of a message with only text — not",
       %{conn: conn} = ctx do
    {:ok, %{message: with_file}} = send_with(conn, ctx, [String.duplicate("e", 64)], "подпись")
    {:ok, %{message: text_only}} = send_with(conn, ctx, [], "только текст")

    edit = fn message ->
      call(
        conn,
        @messages,
        "EditMessage",
        %M.EditMessageRequest{
          channel_id: message.channel_id,
          message_id: message.message_id,
          content: ""
        },
        token: ctx.owner
      )
    end

    assert {:ok, %{message: %M.Message{content: "", attachments: [_]}}} = edit.(with_file)
    assert {:error, "invalid_argument", _, _} = edit.(text_only)
  end

  test "in a direct channel only the author removes a file; a forward keeps its snapshot files",
       %{conn: conn} = ctx do
    hex = String.duplicate("f", 64)
    dm = direct_channel(conn, ctx)
    {:ok, %{message: original}} = send_with(conn, ctx, [hex, hex], "два", channel_id: dm)

    assert {:error, "permission_denied", _, _} =
             delete_attachment(conn, original, 0, hex, ctx.member)

    assert {:ok, %{deleted: false, message: %M.Message{attachments: [_]}}} =
             delete_attachment(conn, original, 0, hex, ctx.owner)

    {:ok, %{message: forwarded}} = forward(conn, ctx, ctx.channel_id, original)

    assert {:error, "permission_denied", _, _} =
             delete_attachment(conn, forwarded, 0, hex, ctx.owner)
  end

  @tag media_filter: :normal
  test "пересылка и личная копия сохраняют предупреждение после выключения фильтра", ctx do
    assert {:ok, _} =
             call(
               ctx.conn,
               "kitsulan.guild.v1.GuildService",
               "UpdateGuild",
               %G.UpdateGuildRequest{guild_id: ctx.guild_id, explicit_content_filter: 2},
               token: ctx.owner
             )

    {:ok, %{message: original}} = send_with(ctx.conn, ctx, [String.duplicate("c", 64)])
    assert [%{media_check: "unverified"}] = original.attachments

    save = %M.SaveMediaRequest{
      channel_id: ctx.channel_id,
      message_id: original.message_id,
      source: {:attachment_index, 0},
      name: "Test"
    }

    {:ok, %{item: item}} = call(ctx.conn, @messages, "SaveMedia", save, token: ctx.member)
    assert item.file.media_check == "unverified"

    assert {:ok, _} =
             call(
               ctx.conn,
               "kitsulan.guild.v1.GuildService",
               "UpdateGuild",
               %G.UpdateGuildRequest{guild_id: ctx.guild_id, explicit_content_filter: 0},
               token: ctx.owner
             )

    {:ok, %{message: copy}} = forward(ctx.conn, ctx, ctx.channel_id, original)
    assert [%{media_check: "unverified", sensitive: true}] = copy.forward.attachments
    send = %M.SendMessageRequest{channel_id: ctx.channel_id, saved_media_id: item.id}
    {:ok, %{message: resent}} = call(ctx.conn, @messages, "SendMessage", send, token: ctx.member)
    assert [%{media_check: "unverified", sensitive: true}] = resent.attachments
  end

  @tag media_filter: :normal
  test "новая пересылка и медиапост учитывают текущий фильтр назначения", ctx do
    hex = String.duplicate("c", 64)
    {:ok, %{message: original}} = send_with(ctx.conn, ctx, [hex])
    assert [%{media_check: ""}] = original.attachments

    assert {:ok, _} =
             call(
               ctx.conn,
               "kitsulan.guild.v1.GuildService",
               "UpdateGuild",
               %G.UpdateGuildRequest{guild_id: ctx.guild_id, explicit_content_filter: 2},
               token: ctx.owner
             )

    {:ok, %{message: copy}} = forward(ctx.conn, ctx, ctx.channel_id, original)
    assert [%{media_check: "unverified", sensitive: true}] = copy.forward.attachments

    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      name: "Кадры",
      kind: :CHANNEL_KIND_MEDIA
    }

    {:ok, %{channel: c}} =
      call(ctx.conn, "kitsulan.guild.v1.GuildService", "CreateChannel", create, token: ctx.owner)

    post = %M.CreateForumPostRequest{
      channel_id: c.channel_id,
      name: "Рейд",
      attachments: [%M.AttachmentRef{blake3: bin(hex), file_name: "raid.png"}]
    }

    {:ok, %{message: starter}} =
      call(ctx.conn, @messages, "CreateForumPost", post, token: ctx.member)

    assert [%{media_check: "unverified", sensitive: true}] = starter.attachments
  end
end
