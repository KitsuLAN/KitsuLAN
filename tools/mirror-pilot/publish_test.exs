# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.MirrorPilotTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.RpcHelpers
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Instance.V1, as: I
  alias Kitsulan.Release.V1, as: R
  @service "kitsulan.release.v1.ReleaseService"
  setup :put_client_ip

  @tag timeout: 110_000
  test "publish revisions through the release RPC", %{conn: conn} do
    dir = System.fetch_env!("PILOT_DIR")
    url = "http://127.0.0.1:#{System.fetch_env!("PILOT_PORT")}"

    for key <- [:files_url, :files_internal_url] do
      previous = Application.fetch_env(:kitsulan, key)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:kitsulan, key, value)
          :error -> Application.delete_env(:kitsulan, key)
        end
      end)

      Application.put_env(:kitsulan, key, url)
    end

    File.write!(Path.join(dir, "issuer"), Kitsulan.Files.issuer())

    {:ok, setup} =
      call(conn, "kitsulan.instance.v1.InstanceService", "SetupInstance", %I.SetupInstanceRequest{
        setup_code: Kitsulan.Instance.SetupCode.issue(),
        instance_name: "Mirror pilot",
        admin_username: "owner",
        admin_password: Base.encode16(:crypto.strong_rand_bytes(16))
      })

    token = setup.session.token
    {:ok, _} = Kitsulan.Admin.set_setting(:cli, "public_files", "true")

    {:ok, %{guild: guild}} =
      call(
        conn,
        "kitsulan.guild.v1.GuildService",
        "CreateGuild",
        %G.CreateGuildRequest{
          name: "Mods",
          initial_channels: [
            %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "chat"},
            %G.InitialChannel{kind: :CHANNEL_KIND_RELEASES, name: "mods"}
          ]
        },
        token: token
      )

    {:ok, state} = Kitsulan.Guilds.state(guild.guild_id)
    {channel, _} = Enum.find(state.channels, fn {_, c} -> c.kind == :releases end)

    upload = fn body ->
      {:ok, up} =
        call(
          conn,
          @service,
          "RequestReleaseUpload",
          %R.RequestReleaseUploadRequest{
            channel_id: channel,
            size_bytes: byte_size(body)
          },
          token: token
        )

      true = String.starts_with?(up.upload_url, url <> "/")

      response =
        Req.put!(up.upload_url,
          auth: {:bearer, up.passport},
          body: body,
          redirect: false,
          retry: false
        )

      assert response.status == 201
      Base.decode16!(response.body["blake3"], case: :lower)
    end

    if System.get_env("PILOT_PUBLISH_ONLY") == "1" do
      measure(conn, channel, token, upload)
    else
      mirror(conn, channel, token, dir, fn file -> upload.(File.read!(Path.join(dir, file))) end)
    end
  end

  defp measure(conn, channel, token, upload) do
    files =
      for i <- 1..1000, do: %R.ReleaseFile{path: "a/#{i}", blake3: upload.(<<i::32, 0::2016>>)}

    for seq <- 1..3 do
      revision = if seq == 3, do: [%{hd(files) | blake3: upload.("new")} | tl(files)], else: files

      request = %R.PublishReleaseRequest{
        channel_id: channel,
        name: "pilot",
        version: "1.#{seq}",
        files: revision
      }

      {us, {:ok, %{message: %{release: release}}}} =
        :timer.tc(fn -> call(conn, @service, "PublishRelease", request, token: token) end)

      assert release.seq == seq and release.file_count == 1000
      IO.puts("PUBLISHED #{seq} #{us} us")

      # Контрольный ref возвращает счётчики узла. Сразу компенсируем его.
      for {file, refs, pins} <- [
            {List.last(files), seq, 1},
            {hd(files), min(2, seq), if(seq == 3, do: 0, else: 1)}
          ] do
        assert {:ok, %{"refs" => count, "pins" => ^pins}} =
                 Kitsulan.Files.reference(release.namespace, file.blake3)

        :ok = Kitsulan.Files.unref(release.namespace, file.blake3)
        assert count == refs + 1
      end
    end
  end

  defp mirror(conn, channel, token, dir, upload) do
    shared = upload.("shared")

    for seq <- [1, 2] do
      files = [
        {"mods/game.pak", upload.("pack#{seq}")},
        {if(seq == 1, do: "a.dat", else: "moved/a.dat"), shared}
      ]

      files = if seq == 1, do: [{"obsolete.dat", upload.("obsolete")} | files], else: files

      {:ok, %{message: %{release: release}}} =
        call(
          conn,
          @service,
          "PublishRelease",
          %R.PublishReleaseRequest{
            channel_id: channel,
            name: "pilot",
            version: "1.#{seq}",
            files: for({path, h} <- files, do: %R.ReleaseFile{path: path, blake3: h})
          },
          token: token
        )

      assert release.seq == seq

      result = %{
        ns: release.namespace,
        files: Map.new(files, fn {path, h} -> {path, Base.encode16(h, case: :lower)} end)
      }

      path = Path.join(dir, "v#{seq}")
      File.write!(path <> ".tmp", Jason.encode!(result))
      File.rename!(path <> ".tmp", path)

      await(dir, if(seq == 1, do: "next", else: "withdraw"))
    end

    request = %R.WithdrawReleaseRequest{channel_id: channel, name: "pilot"}
    {:ok, %{pts: pts}} = call(conn, @service, "WithdrawRelease", request, token: token)
    assert pts > 0
  end

  defp await(dir, flag) do
    assert Enum.any?(1..900, fn _ ->
             Process.sleep(100)
             File.exists?(Path.join(dir, flag))
           end)
  end
end
