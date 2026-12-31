# SPDX-License-Identifier: AGPL-3.0-or-later
alias Kitsunebi.{Index, Passport, Store, Updates}
dir = System.fetch_env!("PILOT_DIR")
Application.put_env(:kitsunebi, :data_dir, Path.join(dir, "store"))
Application.put_env(:kitsunebi, :updates, worker: System.fetch_env!("PILOT_WORKER"))
Application.put_env(:kitsunebi, :port, nil)
{:ok, _} = Application.ensure_all_started(:kitsunebi)
{pub, _} = :crypto.generate_key(:eddsa, :ed25519)
issuer = Passport.issuer(pub)
Application.put_env(:kitsunebi, :trusted_issuers, [issuer])
name = "public:pilot"
ns = Index.ns_key(issuer, name)
:ok = Store.set_public(ns, issuer, name, true)

put = fn bytes ->
  {:ok, upload} = Store.feed(Store.upload(ns, byte_size(bytes)), bytes)
  {:ok, %{hash: hash}} = Store.finish(upload)
  {:ok, _} = Store.ref(ns, hash)
  hash
end

a = put.(File.read!(Path.join(dir, "old")))
middle = File.read!(Path.join(dir, "new"))
b = put.(middle)

pairs =
  if File.exists?(Path.join(dir, "third")) do
    c = put.(File.read!(Path.join(dir, "third")))
    manifest = Jason.encode!(%{
      format: "kitsunebi-release/1", name: "pilot", version: "2", notes: "", includes: [],
      files: [%{path: "mods/map.pak", blake3: Base.encode16(b, case: :lower), size: byte_size(middle)}]
    })
    File.write!(Path.join(dir, "manifest"), Base.encode16(put.(manifest), case: :lower))
    [{a, b}, {b, c}]
  else
    [{a, b}]
  end

for {source, target} <- pairs do
  :ok = Updates.enqueue(ns, source, target)
  :ok =
    Enum.reduce_while(1..600, :timeout, fn _, acc ->
      case Updates.status() do
        %{running: false, queued: 0, last: result} ->
          {:halt, result}

        _ ->
          Process.sleep(50)
          {:cont, acc}
      end
    end)

  {:ok, _, _} = Updates.lookup(ns, source, target)
end

if bin = System.get_env("KN_LAN_TEST_BIN") do
  ip = {127, 0, 0, 1}
  interface = if match?({:unix, :darwin}, :os.type()), do: "lo0", else: "lo"
  host = "kn-" <> Base.encode16(:crypto.strong_rand_bytes(5), case: :lower) <> ".local"
  identity = Path.join(dir, "identity")
  {pin, 0} = System.cmd("sh", ["tools/lan-init.sh", identity, host])
  {:ok, sup} = Supervisor.start_link([], strategy: :one_for_one)
  {:ok, pid} = Supervisor.start_child(sup, Kitsunebi.Lan.listener([dir: identity, ip: ip], 0))
  {:ok, {_, port}} = ThousandIsland.listener_info(pid)
  opts = [ip: ip, worker: bin, host: host, port: port, interfaces: [interface]]
  {:ok, _} = Supervisor.start_child(sup, {Kitsunebi.Lan, opts})
  {_, 0} = System.cmd(bin, ["pair", dir, host, to_string(port), Path.join(identity, "card.der"), String.trim(pin)])
  File.write!(Path.join(dir, "lan.json"), Jason.encode!(%{
    enabled: true, interface: interface, nodes: [%{host: host, address: "127.0.0.1:#{port}"}]
  }))
end

{:ok, server} =
  Bandit.start_link(plug: Kitsunebi.HTTP.Router, ip: {127, 0, 0, 1}, port: 0, startup_log: false)

{:ok, {_, port}} = ThousandIsland.listener_info(server)
IO.puts("READY #{port} #{Base.encode16(a, case: :lower)} #{Base.encode16(b, case: :lower)}")
IO.read(:line)
:ok = Application.stop(:kitsunebi)
