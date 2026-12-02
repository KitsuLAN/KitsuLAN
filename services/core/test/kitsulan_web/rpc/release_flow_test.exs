# Поддельный Kitsunebi для релизов (Р307): помнит запросы ядра; размер файла — от первого байта
# адреса, адрес положенного файла — SHA-256 его байтов (ядро адрес не пересчитывает).
defmodule KitsulanWeb.Rpc.FakeReleaseNode do
  @moduledoc false
  use Plug.Router

  plug :match
  plug Plug.Parsers, parsers: [:json], pass: ["*/*"], json_decoder: Jason
  plug :dispatch

  defp note(entry), do: Agent.update(:fake_release_node, &%{&1 | calls: [entry | &1.calls]})

  defp json(conn, status, body),
    do:
      conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(body))

  post "/v1/ns/:ns/blob/:hex/:action" do
    note({action, ns, hex, if(action == "hold", do: conn.body_params)})
    <<first, _::binary>> = Base.decode16!(hex, case: :lower)

    json(conn, 200, %{
      size: 1000 + first,
      mime: "application/octet-stream",
      meta: %{},
      on_node: true
    })
  end

  put "/v1/ns/:ns/public" do
    note({"public", ns, conn.body_params})
    json(conn, 200, %{public: true})
  end

  put "/v1/ns/:ns/blob" do
    {:ok, bytes, conn} = read_body(conn)
    note({"put", ns, bytes})
    json(conn, 201, %{blake3: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)})
  end

  put "/v1/public/sources" do
    {:ok, token, conn} = read_body(conn)
    note({"sources", token})
    json(conn, 200, %{seq: 1})
  end

  put "/v1/public/releases" do
    {:ok, token, conn} = read_body(conn)
    note({"pointer", token})

    if Agent.get(:fake_release_node, & &1.refuse_pointer),
      do: json(conn, 409, %{error: "stale"}),
      else: json(conn, 200, %{seq: 1})
  end
end

defmodule KitsulanWeb.Rpc.ReleaseFlowTest do
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.RpcHelpers

  alias Kitsulan.{Files, Guilds, Repo}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.{Key, SetupCode}
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.Store
  alias Kitsulan.Release.V1, as: R

  @releases "kitsulan.release.v1.ReleaseService"
  @messages "kitsulan.message.v1.MessageService"

  setup :put_client_ip

  setup do
    {:ok, _} =
      Agent.start_link(fn -> %{calls: [], refuse_pointer: false} end, name: :fake_release_node)

    {:ok, server} =
      Bandit.start_link(plug: KitsulanWeb.Rpc.FakeReleaseNode, port: 0, startup_log: false)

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
          name: "Моды",
          initial_channels: [
            %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "общий"},
            %G.InitialChannel{kind: :CHANNEL_KIND_RELEASES, name: "релизы"}
          ]
        },
        token: owner
      )

    {:ok, state} = Guilds.state(guild.guild_id)
    by_kind = Map.new(state.channels, fn {id, channel} -> {channel.kind, id} end)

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

    %{
      owner: owner,
      member: member.session.token,
      guild_id: guild.guild_id,
      releases: by_kind[:releases],
      text: by_kind[:text],
      ns: "kitsulan:public:#{guild.guild_id}"
    }
  end

  defp public_files!(on),
    do: {:ok, _} = Kitsulan.Admin.set_setting(:cli, "public_files", to_string(on))

  defp calls, do: Agent.get(:fake_release_node, & &1.calls) |> Enum.reverse()
  defp forget_calls, do: Agent.update(:fake_release_node, &%{&1 | calls: []})

  defp hash(byte), do: :binary.copy(<<byte>>, 32)
  defp hex(byte), do: Base.encode16(hash(byte), case: :lower)

  defp publish(conn, ctx, name, version, files, token \\ nil) do
    call(
      conn,
      @releases,
      "PublishRelease",
      %R.PublishReleaseRequest{
        channel_id: ctx.releases,
        name: name,
        version: version,
        notes: "заметки",
        files: for({path, byte} <- files, do: %R.ReleaseFile{path: path, blake3: hash(byte)})
      },
      token: token || ctx.owner
    )
  end

  # Поля подписанного документа — после проверки подписи ключом инстанса.
  defp pointer!(token, typ \\ "kitsunebi-release") do
    [header64, claims64, signature64] = String.split(token, ".")
    signature = Base.url_decode64!(signature64, padding: false)

    assert :crypto.verify(:eddsa, :none, header64 <> "." <> claims64, signature, [
             Key.public_key(),
             :ed25519
           ])

    assert Base.url_decode64!(header64, padding: false) ==
             ~s({"alg":"EdDSA","typ":"#{typ}"})

    Jason.decode!(Base.url_decode64!(claims64, padding: false))
  end

  defp pointers, do: for({"pointer", token} <- calls(), do: pointer!(token))

  test "publishing waits for the instance switch and the publish right", %{conn: conn} = ctx do
    request = %R.RequestReleaseUploadRequest{channel_id: ctx.releases, size_bytes: 1000}

    assert {:error, "failed_precondition", _, _} =
             call(conn, @releases, "RequestReleaseUpload", request, token: ctx.owner)

    {:ok, info} =
      call(
        conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Inst.GetInstanceInfoRequest{}
      )

    refute info.public_files

    public_files!(true)

    {:ok, info} =
      call(
        conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Inst.GetInstanceInfoRequest{}
      )

    assert info.public_files

    {:ok, up} = call(conn, @releases, "RequestReleaseUpload", request, token: ctx.owner)
    assert up.upload_url =~ "/v1/ns/#{ctx.ns}/blob"

    # Участник без права, текстовый канал — нет.
    assert {:error, "permission_denied", _, _} =
             call(conn, @releases, "RequestReleaseUpload", request, token: ctx.member)

    assert {:error, "invalid_argument", _, _} =
             call(
               conn,
               @releases,
               "RequestReleaseUpload",
               %{request | channel_id: ctx.text},
               token: ctx.owner
             )

    assert {:error, "permission_denied", _, _} =
             publish(conn, ctx, "mods", "1.0", [{"a.jar", 1}], ctx.member)
  end

  test "a version: refs and pins, a manifest, a signed pointer, a release message",
       %{conn: conn} = ctx do
    public_files!(true)

    {:ok, %{message: message}} =
      publish(conn, ctx, " Сборка ", "1.0", [{"mods/a.jar", 1}, {"config/b.toml", 2}])

    assert message.kind == :MESSAGE_KIND_RELEASE
    release = message.release
    assert {release.name, release.version, release.seq} == {"Сборка", "1.0", 1}
    assert {release.file_count, release.size_bytes} == {2, 1001 + 1002}
    assert release.namespace == ctx.ns
    refute release.superseded or release.withdrawn

    [{"public", ns, %{"public" => true}} | rest] = calls()
    assert ns == ctx.ns
    assert [{"ref", _, h1, nil}, {"ref", _, h2, nil}, {"put", _, manifest_json} | _] = rest
    assert {h1, h2} == {hex(1), hex(2)}

    manifest = Jason.decode!(manifest_json)
    assert manifest["format"] == "kitsunebi-release/1"
    assert manifest["name"] == "Сборка"

    assert manifest["files"] == [
             %{"path" => "mods/a.jar", "blake3" => hex(1), "size" => 1001},
             %{"path" => "config/b.toml", "blake3" => hex(2), "size" => 1002}
           ]

    manifest_hex = Base.encode16(:crypto.hash(:sha256, manifest_json), case: :lower)
    assert release.manifest == Base.decode16!(manifest_hex, case: :lower)

    pins = for {"hold", _, h, %{"pin" => true}} <- calls(), do: h
    assert Enum.sort(pins) == Enum.sort([hex(1), hex(2), manifest_hex])

    assert [pointer] = pointers()

    assert pointer == %{
             "iss" => Files.issuer(),
             "namespace" => ctx.ns,
             "name" => "Сборка",
             "seq" => 1,
             "manifest" => manifest_hex,
             "withdrawn" => false,
             "iat" => pointer["iat"]
           }

    # Версию релиза не правят и не удаляют.
    assert {:error, "failed_precondition", _, _} =
             call(
               conn,
               @messages,
               "DeleteMessages",
               %M.DeleteMessagesRequest{
                 channel_id: ctx.releases,
                 message_ids: [message.message_id]
               },
               token: ctx.owner
             )

    assert {:error, "failed_precondition", _, _} =
             call(
               conn,
               @messages,
               "EditMessage",
               %M.EditMessageRequest{
                 channel_id: ctx.releases,
                 message_id: message.message_id,
                 content: "правка"
               },
               token: ctx.owner
             )

    # Обычное сообщение в канал «Релизы» не пишут.
    assert {:error, "invalid_argument", _, _} =
             call(
               conn,
               @messages,
               "SendMessage",
               %M.SendMessageRequest{channel_id: ctx.releases, content: "привет"},
               token: ctx.owner
             )
  end

  test "a hotfix supersedes the version before it and unpins only what it dropped",
       %{conn: conn} = ctx do
    public_files!(true)
    {:ok, %{message: first}} = publish(conn, ctx, "mods", "1.0", [{"a.jar", 1}, {"b.jar", 2}])
    forget_calls()

    {:ok, %{message: second}} = publish(conn, ctx, "mods", "1.1", [{"a.jar", 1}, {"b.jar", 3}])
    assert second.release.seq == 2
    assert [%{"seq" => 2}] = pointers()

    {:ok, old} = Store.fetch(ctx.releases, first.message_id)
    assert old.release["superseded"] == true

    # Закрепы прежней версии сняты все: общий файл держит закреп новой.
    unpinned = for {"hold", _, h, %{"pin" => false}} <- calls(), do: h
    first_manifest = Base.encode16(first.release.manifest, case: :lower)
    assert Enum.sort(unpinned) == Enum.sort([hex(1), hex(2), first_manifest])

    pinned = for {"hold", _, h, %{"pin" => true}} <- calls(), do: h
    assert hex(1) in pinned and hex(3) in pinned
  end

  test "withdrawing: a withdrawn pointer, marked versions, files of all versions let go",
       %{conn: conn} = ctx do
    public_files!(true)
    {:ok, %{message: first}} = publish(conn, ctx, "mods", "1.0", [{"a.jar", 1}])
    {:ok, %{message: second}} = publish(conn, ctx, "mods", "1.1", [{"a.jar", 2}])
    forget_calls()

    # Снять можно и при выключенных публичных файлах.
    public_files!(false)
    request = %R.WithdrawReleaseRequest{channel_id: ctx.releases, name: "mods"}

    assert {:error, "permission_denied", _, _} =
             call(conn, @releases, "WithdrawRelease", request, token: ctx.member)

    {:ok, %{pts: pts}} = call(conn, @releases, "WithdrawRelease", request, token: ctx.owner)
    assert pts > 0

    assert [%{"seq" => 3, "withdrawn" => true, "manifest" => nil}] = pointers()

    for id <- [first.message_id, second.message_id] do
      {:ok, message} = Store.fetch(ctx.releases, id)
      assert message.release["withdrawn"] == true
    end

    # В очереди снятия — файлы обеих версий; закреплена только последняя.
    queued =
      Repo.all(
        from r in "file_releases", where: r.namespace == ^ctx.ns, select: {r.blake3, r.pinned}
      )

    assert {hash(1), false} in queued
    assert {hash(2), true} in queued
    assert length(queued) == 4

    assert Repo.all(from f in "release_files", select: f.blake3) == []
    assert {:ok, %{pts: 0}} = call(conn, @releases, "WithdrawRelease", request, token: ctx.owner)
  end

  test "requests out of the rules are refused before the node is touched", %{conn: conn} = ctx do
    public_files!(true)

    for {name, files} <- [
          {"a/b", [{"x", 1}]},
          {"mods", [{"../x", 1}]},
          {"mods", [{"C:/x", 1}]},
          {"mods", [{"a//b", 1}]},
          {"mods", [{"a", 1}, {"a", 2}]},
          {"mods", []}
        ] do
      assert {:error, "invalid_argument", _, _} = publish(conn, ctx, name, "1.0", files)
    end

    assert calls() == []
  end

  test "a version over the community quota is refused and its refs let go", %{conn: conn} = ctx do
    public_files!(true)
    {:ok, _} = Kitsulan.Admin.set_setting(:cli, "large_quota_guild_bytes", to_string(1024 * 1024))

    # Квота — не меньше МиБ: её целиком занимает прежний релиз.
    Repo.insert_all("release_files", [
      %{guild_id: ctx.guild_id, name: "old", seq: 1, blake3: hash(9), size: 1024 * 1024}
    ])

    assert {:error, "failed_precondition", %{message: text}, _} =
             publish(conn, ctx, "mods", "1.0", [{"a.jar", 1}])

    assert text =~ "файлы сообщества"

    queued = Repo.all(from r in "file_releases", where: r.namespace == ^ctx.ns, select: r.blake3)
    assert queued == [hash(1)]
    assert pointers() == []
  end

  test "a pointer the node refuses leaves no version behind", %{conn: conn} = ctx do
    public_files!(true)
    Agent.update(:fake_release_node, &%{&1 | refuse_pointer: true})

    assert {:error, "unavailable", _, _} = publish(conn, ctx, "mods", "1.0", [{"a.jar", 1}])

    assert Repo.all(from m in "messages", where: m.channel_id == ^ctx.releases, select: m.id) ==
             []

    queued =
      Repo.all(
        from r in "file_releases", where: r.namespace == ^ctx.ns, select: {r.blake3, r.pinned}
      )

    assert {hash(1), true} in queued
  end

  test "mirrors: the community sets them, the core signs the list with its node first",
       %{conn: conn} = ctx do
    set = fn mirrors, token ->
      call(
        conn,
        @releases,
        "SetReleaseSources",
        %R.SetReleaseSourcesRequest{channel_id: ctx.releases, mirrors: mirrors},
        token: token
      )
    end

    get = fn token ->
      call(
        conn,
        @releases,
        "GetReleaseSources",
        %R.GetReleaseSourcesRequest{channel_id: ctx.releases},
        token: token
      )
    end

    assert {:error, "failed_precondition", _, _} = set.(["https://mirror.example"], ctx.owner)
    public_files!(true)

    {:ok, %{mirrors: mirrors}} =
      set.([" https://mirror.example ", "http://10.0.0.5:4200"], ctx.owner)

    assert mirrors == ["https://mirror.example", "http://10.0.0.5:4200"]

    [{"public", ns, _}, {"sources", token}] = calls()
    assert ns == ctx.ns

    assert %{
             "iss" => issuer,
             "namespace" => namespace,
             "sources" => sources,
             "seq" => 1
           } = pointer!(token, "kitsunebi-sources")

    assert {issuer, namespace} == {Files.issuer(), ctx.ns}
    assert sources == [Files.url(), "https://mirror.example", "http://10.0.0.5:4200"]

    # Видит список и участник; менять — только с правом публиковать.
    {:ok, got} = get.(ctx.member)
    assert {got.instance, got.mirrors} == {Files.url(), mirrors}
    assert {:error, "permission_denied", _, _} = set.([], ctx.member)

    for bad <- [["https://x/"], ["ftp://x"], ["https://a", "https://a"], [Files.url()]],
        do: assert({:error, "invalid_argument", _, _} = set.(bad, ctx.owner))

    forget_calls()
    {:ok, %{mirrors: []}} = set.([], ctx.owner)
    [{"public", _, _}, {"sources", token}] = calls()
    assert %{"sources" => [instance], "seq" => 2} = pointer!(token, "kitsunebi-sources")
    assert instance == Files.url()
  end
end
