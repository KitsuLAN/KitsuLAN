# SPDX-License-Identifier: AGPL-3.0-or-later
# Запуск из services/core с MIX_ENV=test и отдельной базой, см. RECOVERY.md.
alias Kitsulan.{Files, Repo}
true = Mix.env() == :test
true = Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox
:ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
[[0]] = Repo.query!("SELECT count(*) FROM swarm_epochs").rows
[[0]] = Repo.query!("SELECT count(*) FROM swarm_grants").rows
Application.put_env(:kitsulan, :swarm_pass_days, 0)

root =
  Path.join(System.tmp_dir!(), "swarm-drill-" <> Base.url_encode64(:crypto.strong_rand_bytes(16)))

:ok = File.mkdir(root)
:ok = File.chmod(root, 0o700)

try do
  File.write!(Path.join(root, "node.exs"), ~S"""
  [issuer,dir]=System.argv()
  Application.put_env(:kitsunebi,:trusted_issuers,[issuer])
  Application.put_env(:kitsunebi,:data_dir,dir)
  {:ok,_}=Application.ensure_all_started(:kitsunebi)
  {:ok,pid}=Bandit.start_link(plug: Kitsunebi.HTTP.Router, ip: {127,0,0,1}, port: 0)
  {:ok,{_,port}}=ThousandIsland.listener_info(pid)
  IO.puts("SERVER #{port}")
  IO.read(:stdio,:line)
  :ok=Application.stop(:kitsunebi)
  """)

  node_project = Path.expand("../../kitsunebi", __DIR__)

  env =
    for {k, _} <- System.get_env(),
        String.starts_with?(k, "KITSUNEBI_"),
        do: {String.to_charlist(k), false}

  dir = Path.join(root, "node-#{Base.url_encode64(:crypto.strong_rand_bytes(8))}")

  start = fn dir ->
    port =
      Port.open({:spawn_executable, System.find_executable("mix")}, [
        :binary,
        :exit_status,
        {:line, 2000},
        {:cd, node_project},
        {:env, env},
        {:args, ["run", "--no-start", "--no-compile", root <> "/node.exs", Files.issuer(), dir]}
      ])

    receive do
      {^port, {:data, {:eol, "SERVER " <> n}}} ->
        base = "http://127.0.0.1:" <> n
        Application.put_env(:kitsulan, :files_url, base)
        Application.put_env(:kitsulan, :files_internal_url, base)
        {port, base}
    after
      15000 -> raise("node timeout")
    end
  end

  stop = fn port ->
    Port.command(port, "stop\n")

    receive do
      {^port, {:exit_status, 0}} -> :ok
    after
      10000 -> raise("node stop timeout")
    end
  end

  {node, base} = start.(dir)
  ns = Files.namespace(42, 0)
  url = base <> "/v1/ns/" <> ns
  now = System.system_time(:second)
  headers = fn token -> [{"kitsunebi-passport", token}] end

  up =
    Files.sign(%{
      "action" => "cas:upload",
      "namespace" => ns,
      "sub" => "42",
      "max_bytes" => 1_000_000,
      "iat" => now,
      "exp" => now + 300
    })

  data = :crypto.strong_rand_bytes(200_000)

  %{status: 201, body: %{"blake3" => hex}} =
    Req.put!(url <> "/blob", headers: headers.(up), body: data)

  scope = %{"action" => "cas:swarm4", "serial" => 1, "resource" => "blake3:" <> hex}
  {:ok, a} = Files.swarm_pass(42, ns, scope, 0)
  0 = a.expires_at
  %{status: 200, body: %{"key" => key}} = Req.post!(url <> "/key", headers: headers.(a.passport))
  path = "/v1/ns/#{ns}/swarm/#{key}/blob/#{hex}"
  %{status: 200, body: ^data} = Req.get!(base <> path)
  %{status: 200} = Req.get!(url <> "/blob/#{hex}/torrent?key=#{key}&name=one")
  stop.(node)
  stale = dir <> "-stale"
  File.cp_r!(dir, stale)
  {node, base} = start.(dir)
  %{status: 200, body: ^data} = Req.get!(base <> path)

  Repo.query!("INSERT INTO swarm_epochs(namespace,user_id,epoch,pending) VALUES($1,42,0,false)", [
    ns
  ])

  Repo.query!(
    "INSERT INTO swarm_grants(namespace,user_id,resource,epoch,expires) VALUES($1,42,$2,0,0)",
    [ns, scope["resource"]]
  )

  1 = Files.Swarm.drain()
  %{status: 403} = Req.get!(base <> path)
  stop.(node)
  {node, base} = start.(dir)
  %{status: 403} = Req.get!(base <> path)

  Repo.query!(
    "UPDATE swarm_grants SET serial=2,active=false,seq=seq+1,blocked=false,pending=true WHERE namespace=$1 AND user_id=42",
    [ns]
  )

  1 = Files.Swarm.drain()
  %{status: 401} = Req.get!(base <> path)
  %{status: 403} = Req.post!(base <> "/v1/ns/#{ns}/key", headers: headers.(a.passport))
  {:ok, newpass} = Files.swarm_pass(42, ns, Map.put(scope, "serial", 2), 0)

  %{status: 200, body: ^data} =
    Req.get!(base <> "/v1/ns/#{ns}/swarm/#{newpass.passport}/blob/#{hex}")

  stop.(node)
  {node, base} = start.(stale)
  # Снимок действительно был сделан до ограничения.
  %{status: 200, body: ^data} = Req.get!(base <> path)
  2 = Files.Swarm.restore!()
  %{status: 401} = Req.get!(base <> path)
  %{status: 403} = Req.post!(base <> "/v1/ns/#{ns}/key", headers: headers.(a.passport))
  2 = Files.Swarm.restore!()
  IO.puts("K10.3.4 stale SQLite restored, scoped revoke verified twice")

  Repo.query!("UPDATE swarm_epochs SET epoch=1,pending=true WHERE namespace=$1 AND user_id=42", [
    ns
  ])

  1 = Files.Swarm.drain()
  stop.(node)
  {node, base} = start.(dir)
  1 = Files.Swarm.restore!()
  %{status: 403} = Req.post!(base <> "/v1/ns/#{ns}/key", headers: headers.(newpass.passport))
  IO.puts("K10.3.4 stale SQLite global epoch verified")

  %{status: 401} = Req.get!(base <> path)
  %{status: 403} = Req.post!(base <> "/v1/ns/#{ns}/key", headers: headers.(a.passport))
  {:ok, b} = Files.swarm_pass(42, ns, scope, 1)
  %{status: 200, body: ^data} = Req.get!(base <> "/v1/ns/#{ns}/swarm/#{b.passport}/blob/#{hex}")
  stop.(node)
  IO.puts("K10.3: upload, scoped key, web seed, torrent, revoke, restart, new epoch OK")
after
  File.rm_rf!(root)
end
