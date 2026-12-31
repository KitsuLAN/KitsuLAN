# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsuLAN.ReleaseLanTest do
  use ExUnit.Case, async: false
  alias Kitsunebi.{Store, Passport, Quota, Lan}

  # Hold the first two requests until both HTTPS listeners are in flight.
  defmodule Gate do
    def init(opts), do: opts

    def call(conn, {owner, index}) do
      [range] = Plug.Conn.get_req_header(conn, "range")
      send(owner, {:read, index, range, self()})

      receive do
        :serve -> Kitsunebi.Lan.Public.call(conn, [])
        :offline -> Plug.Conn.send_resp(conn, 503, "")
      after
        10_000 -> Plug.Conn.send_resp(conn, 504, "")
      end
    end
  end

  defp identity(dir, host) do
    {pin, 0} = System.cmd("sh", ["tools/lan-init.sh", dir, host])
    [Path.join(dir, "card.der"), String.trim(pin)]
  end

  @tag tmp_dir: true, timeout: 180_000
  test "Tauri discovery, resume, certificate substitution and absent announcement", %{
    tmp_dir: tmp
  } do
    bin = Path.expand(System.fetch_env!("KN_LAN_TEST_BIN"))
    interface = if match?({:unix, :darwin}, :os.type()), do: "lo0", else: "lo"
    host = "kn-" <> Base.encode16(:crypto.strong_rand_bytes(5), case: :lower) <> ".local"
    dir = Path.expand(tmp)
    original = Path.join(dir, "original")
    replacement = Path.join(dir, "replacement")
    [card, pin] = identity(original, host)
    identity(replacement, host)

    assert {_, status} =
             System.cmd("sh", ["tools/lan-init.sh", original, host], stderr_to_stdout: true)

    assert status != 0
    {pub, _} = :crypto.generate_key(:eddsa, :ed25519)
    issuer = Passport.issuer(pub)
    name = "bench:" <> host
    ns = Quota.bind(issuer, name)
    :ok = Store.set_public(ns, issuer, name, true)
    data = :binary.copy(<<47>>, 6_292_155) <> pub
    {:ok, u} = Store.feed(Store.upload(ns, byte_size(data)), data)
    {:ok, %{hash: hash}} = Store.finish(u)
    {:ok, _} = Store.ref(ns, hash)

    v4 = {127, 0, 0, 1}
    pid = start_supervised!(Lan.listener([dir: original, ip: v4], 0))
    {:ok, {_, port}} = ThousandIsland.listener_info(pid)
    opts = [ip: v4, worker: bin, host: host, port: port, interfaces: [interface]]
    start_supervised!({Lan, opts})
    File.write!(Path.join(dir, "expected"), data)

    File.write!(
      Path.join(dir, "lan.json"),
      Jason.encode!(%{
        enabled: true,
        interface: interface,
        nodes: [%{host: host, address: "127.0.0.1:#{port}"}]
      })
    )

    check = fn mode ->
      {result, status} =
        System.cmd(
          "cargo",
          [
            "test",
            "--locked",
            "--offline",
            "-p",
            "kitsulan-tauri",
            "releases::lan::tests::loopback",
            "--",
            "--exact",
            "--ignored"
          ],
          cd: System.fetch_env!("KITSULAN_CLIENTS"),
          env: [
            {"KL_LAN_DIR", dir},
            {"KL_LAN_CASE", mode},
            {"KL_LAN_CARD", card},
            {"KL_LAN_PIN", pin}
          ],
          stderr_to_stdout: true
        )

      assert status == 0 and result =~ "1 passed", result
    end

    check.("success")
    parallel(dir, bin, interface, check)
    :ok = Store.set_public(ns, issuer, name, false)
    check.("private")
    :ok = Store.set_public(ns, issuer, name, true)
    stop_supervised!(Lan)
    stop_supervised!(Lan.Public)
    start_supervised!(Lan.listener([dir: replacement, ip: v4], port))
    start_supervised!({Lan, opts})
    check.("replacement")
    stop_supervised!(Lan)
    check.("absent")
    check.("unpaired")
  end

  defp parallel(dir, bin, interface, check) do
    config = Path.join(dir, "lan.json")
    original = File.read!(config)
    ip = {127, 0, 0, 1}

    nodes =
      for index <- [1, 2] do
        host = "kn-" <> Base.encode16(:crypto.strong_rand_bytes(5), case: :lower) <> ".local"
        identity = Path.join(dir, host)
        [card, pin] = identity(identity, host)

        opts = [
          ip: ip,
          port: 0,
          scheme: :https,
          plug: {Gate, {self(), index}},
          keyfile: Path.join(identity, "key.pem"),
          certfile: Path.join(identity, "cert.pem")
        ]

        listener = start_supervised!({Bandit, opts}, id: {:https, index})
        {:ok, {_, port}} = ThousandIsland.listener_info(listener)

        start_supervised!(
          {Lan, [ip: ip, worker: bin, host: host, port: port, interfaces: [interface]]},
          id: {:mdns, index}
        )

        {_, 0} = System.cmd(bin, ["pair", dir, host, to_string(port), card, pin])
        %{host: host, address: "127.0.0.1:#{port}"}
      end

    File.write!(config, Jason.encode!(%{enabled: true, interface: interface, nodes: nodes}))
    task = Task.async(fn -> check.("parallel") end)
    assert_receive {:read, 1, first, a}, 30_000
    assert_receive {:read, 2, second, b}, 5_000
    refute first == second
    send(b, :serve)
    assert_receive {:read, 2, failed, c}, 5_000
    send(c, :offline)
    stop_supervised!({:mdns, 2})
    stop_supervised!({:https, 2})
    send(a, :serve)

    served =
      for _ <- 1..5 do
        assert_receive {:read, 1, range, pid}, 5_000
        send(pid, :serve)
        range
      end

    assert failed in served
    assert length(Enum.uniq([first, second | served])) == 7
    Task.await(task, 15_000)
    stop_supervised!({:mdns, 1})
    stop_supervised!({:https, 1})
    File.write!(config, original)
  end
end
