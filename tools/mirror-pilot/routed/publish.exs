# SPDX-License-Identifier: AGPL-3.0-or-later
if Mix.env() != :test, do: raise("Requires MIX_ENV=test")
ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(Kitsulan.Repo, :manual)

defmodule PublicPatchPilot do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.RpcHelpers
  alias Kitsulan.{Files, Guilds}
  alias Kitsulan.Files.{Node, Public}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Release.V1, as: R
  setup :put_client_ip

  @tag timeout: 120_000
  test "publish two releases and wait for an automatic delta", %{conn: conn} do
    dir = System.fetch_env!("PILOT_DIR")
    issuer = Files.issuer()
    File.write!(Path.join(dir, "key"), issuer)
    File.rename!(Path.join(dir, "key"), Path.join(dir, "issuer"))
    port_file = Path.join(dir, "port")

    assert Enum.any?(1..300, fn _ ->
             Process.sleep(100)
             File.exists?(port_file)
           end)

    port = File.read!(port_file) |> String.to_integer()
    base = "http://127.0.0.1:#{port}"
    Application.put_env(:kitsulan, :files_url, base)
    Application.delete_env(:kitsulan, :files_internal_url)

    assert Enum.any?(1..100, fn _ ->
             Process.sleep(200)
             Files.ready(500) == :ok
           end)

    {:ok, setup} =
      call(
        conn,
        "kitsulan.instance.v1.InstanceService",
        "SetupInstance",
        %Kitsulan.Instance.V1.SetupInstanceRequest{
          setup_code: Kitsulan.Instance.SetupCode.issue(),
          instance_name: "Pilot",
          admin_username: "owner",
          admin_password: Base.url_encode64(:crypto.strong_rand_bytes(24))
        }
      )

    token = setup.session.token

    {:ok, %{guild: guild}} =
      call(
        conn,
        "kitsulan.guild.v1.GuildService",
        "CreateGuild",
        %G.CreateGuildRequest{
          name: "Mods",
          initial_channels: [
            %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "chat"},
            %G.InitialChannel{kind: :CHANNEL_KIND_RELEASES, name: "releases"}
          ]
        },
        token: token
      )

    {:ok, state} = Guilds.state(guild.guild_id)
    {channel, _} = Enum.find(state.channels, fn {_, ch} -> ch.kind == :releases end)
    {:ok, _} = Kitsulan.Admin.set_setting(:cli, "public_files", "true")
    {:ok, %{"mode" => "source", "automatic" => false}} = Node.knd1()
    ns = Public.namespace(guild.guild_id)
    :ok = Public.open(ns)

    [{old, from}, {new, to}] =
      for {file, seq} <- [{"old", 1}, {"new", 2}] do
        if seq == 2 do
          {:ok, %{"automatic" => true}} = Node.put_knd1(:cli, true)
        end

        bytes = File.read!(Path.join(dir, file))
        {:ok, hex} = Public.put(ns, bytes)

        request = %R.PublishReleaseRequest{
          channel_id: channel,
          name: "Pilot",
          version: "#{seq}.0",
          files: [%R.ReleaseFile{path: "mods/map.pak", blake3: Base.decode16!(hex, case: :mixed)}]
        }

        {:ok, %{message: msg}} =
          call(conn, "kitsulan.release.v1.ReleaseService", "PublishRelease", request,
            token: token
          )

        assert msg.release.seq == seq
        assert msg.release.size_bytes == byte_size(bytes)
        IO.puts("Published #{msg.release.version} #{hex}")
        {hex, Base.encode16(msg.release.manifest, case: :lower)}
      end

    assert Enum.any?(1..300, fn _ ->
             Process.sleep(100)

             case Req.get!("#{base}/v1/public/#{new}/updates/#{old}", retry: false) do
               %{status: 200, body: %{"artifacts" => %{"knd1" => _}}} -> true
               _ -> false
             end
           end)

    {:ok, %{"automatic" => false} = config} = Node.put_knd1(:cli, false)

    if Map.has_key?(config, "statistics") do
      now = System.system_time(:second)

      passport =
        Files.sign(%{
          "sub" => "core",
          "action" => "node:settings",
          "iat" => now,
          "exp" => now + 60
        })

      headers = [{"kitsunebi-passport", passport}]

      assert Enum.any?(1..100, fn _ ->
               Process.sleep(100)

               %{status: 200, body: %{"releases" => [job]}} =
                 Req.get!("#{base}/v1/node/knd1/releases?after=0", headers: headers, retry: false)

               assert %{
                        "seq" => 2,
                        "from" => ^from,
                        "to" => ^to,
                        "namespace" => ^ns,
                        "name" => "Pilot",
                        "issuer" => ^issuer,
                        "failed" => 0
                      } = job

               match?(%{"state" => "done", "completed" => 1, "remaining" => 0}, job)
             end)

      {:ok, %{"statistics" => stats}} = Node.knd1()
      IO.inspect(stats, label: "Completed release 2")
      assert stats["patches"] == 1
      assert stats["results"]["generated"]["count"] == 1
    end
  end
end
