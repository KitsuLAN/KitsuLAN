# SPDX-License-Identifier: AGPL-3.0-or-later
alias Kitsunebi.{Updates, Release, Mirror}
dir = System.fetch_env!("PILOT_DIR")
role = System.fetch_env!("PILOT_ROLE")
Application.put_env(:kitsunebi, :data_dir, Path.join(dir, role))
Application.put_env(:kitsunebi, :shard_max_bytes, 128 * 1024 * 1024)
Application.put_env(:kitsunebi, :port, nil)
issuer_path = Path.join(dir, "issuer")
source = System.get_env("PILOT_SOURCE")

if role == "origin" do
  Application.put_env(:kitsunebi, :trusted_issuers_file, issuer_path)
  Application.put_env(:kitsunebi, :stats_issuers_file, issuer_path)
else
  Application.put_env(:kitsunebi, :follow, [File.read!(issuer_path) <> "@" <> source])
end

if System.get_env("PILOT_PUBLISH_ONLY") == "1" do
  Application.put_env(:kitsunebi, :disk_reserve_bytes, 4 * 1024 * 1024 * 1024)
  Application.put_env(:kitsunebi, :updates, worker: nil, mirror: false, generate: false)
else
  if System.get_env("KITSUNEBI_UPDATE_MIRROR") == "apply-only" do
    settings = Application.fetch_env!(:kitsunebi, :updates)
    true = Keyword.fetch!(settings, :mirror)
    false = Keyword.fetch!(settings, :generate)
  else
    Application.put_env(:kitsunebi, :updates,
      worker: System.fetch_env!("PILOT_WORKER"),
      mirror: not String.starts_with?(role, "full")
    )
  end
end

{:ok, _} = Application.ensure_all_started(:kitsunebi)

{:ok, server} =
  Bandit.start_link(plug: Kitsunebi.HTTP.Router, ip: {127, 0, 0, 1}, port: 0, startup_log: false)

{:ok, {_, port}} = ThousandIsland.listener_info(server)
reply = fn obj -> IO.puts("PILOT " <> Jason.encode!(obj)) end
reply.(%{port: port})

for line <- IO.stream(:stdio, :line) do
  case String.trim(line) do
    "status" ->
      status = Updates.status()
      reply.(%{busy: status.running or status.queued > 0, last: inspect(status.last)})

    "artifacts" ->
      rows =
        Kitsunebi.Index.query("""
        SELECT a.refs,b.refs,u.kind,u.size FROM update_artifacts u
        JOIN objects a ON a.ns=u.ns AND a.hash=u.a
        JOIN objects b ON b.ns=u.ns AND b.hash=u.b
        ORDER BY u.kind
        """)

      reply.(%{artifacts: rows})

    "sync" ->
      issuer = File.read!(issuer_path)
      ns = Jason.decode!(File.read!(Path.join(dir, "v1")))["ns"]
      {before_cpu, _} = :erlang.statistics(:runtime)
      {us, :ok} = :timer.tc(fn -> Mirror.sync(issuer, [source]) end)
      {after_cpu, _} = :erlang.statistics(:runtime)
      [token] = Release.find(ns, "pilot")
      {:ok, %{seq: seq, issuer: ^issuer, manifest: hash}} = Release.verify(token)

      reply.(%{
        seq: seq,
        manifest: hash && Base.encode16(hash, case: :lower),
        us: us,
        cpu_ms: after_cpu - before_cpu
      })

    "stop" ->
      :ok = Application.stop(:kitsunebi)
      System.stop(0)
      Process.sleep(:infinity)
  end
end
