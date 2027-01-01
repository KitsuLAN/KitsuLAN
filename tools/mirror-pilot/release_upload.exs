# SPDX-License-Identifier: AGPL-3.0-or-later
unless Mix.env() == :test and
         not Enum.any?(System.get_env(), fn {k, _} -> String.starts_with?(k, "KITSUNEBI_") end),
       do: raise("use MIX_ENV=test without KITSUNEBI_* overrides")

# Adapted from Kitsunebi dbb6ce2, bench/pack.exs. Only synthetic objects on loopback.
defmodule ReleaseUploadBench do
  alias Kitsunebi.{Passport, Native}
  def init(opts), do: opts

  def call(conn, counters) do
    :atomics.add(counters, 1, 1)

    if conn.method in ["PUT", "POST"] do
      [size] = Plug.Conn.get_req_header(conn, "content-length")
      :atomics.add(counters, 2, String.to_integer(size))
    end

    Kitsunebi.HTTP.Router.call(conn, Kitsunebi.HTTP.Router.init([]))
  end

  def run do
    bin = Path.expand("../kitsunebi-core/http/target/release/kn-pack")
    true = File.regular?(bin)

    root =
      Path.join(System.tmp_dir!(), "kn-pack-" <> Base.encode16(:crypto.strong_rand_bytes(12)))

    File.mkdir!(root)

    try do
      Application.put_env(:kitsunebi, :data_dir, Path.join(root, "node"))
      Application.put_env(:kitsunebi, :disk_reserve_bytes, 8 * 1024 * 1024 * 1024)
      Application.put_env(:kitsunebi, :shard_layout, :packed)
      Mix.Task.run("app.start")
      {pub, key} = :crypto.generate_key(:eddsa, :ed25519)
      issuer = Passport.issuer(pub)
      Application.put_env(:kitsunebi, :trusted_issuers, [issuer])
      counts = :atomics.new(2, [])
      {:ok, pid} = Bandit.start_link(plug: {__MODULE__, counts}, ip: {127, 0, 0, 1}, port: 0)
      {:ok, {_, port}} = ThousandIsland.listener_info(pid)
      base = "http://127.0.0.1:#{port}"
      tree = Path.join(root, "tree")
      File.mkdir!(tree)

      now = System.system_time(:second)

      run = fn ns, mode ->
        sign = fn fields ->
          Passport.sign(
            Map.merge(
              %{"iss" => issuer, "namespace" => ns, "iat" => now, "exp" => now + 600},
              fields
            ),
            key
          )
        end

        up = sign.(%{"action" => "cas:upload", "max_bytes" => 2_097_152})
        read = sign.(%{"action" => "cas:download", "resource" => "*"})
        url = base <> "/v1/ns/" <> ns <> "/blob"

        for phase <- ["first", "repeat", "change"] do
          objects =
            for i <- 1..1000 do
              bytes = if phase == "change" and i == 2, do: "new", else: <<i::64, 0::1984>>
              path = "item-#{i}.dat"
              if mode != "single", do: File.write!(Path.join(tree, path), bytes)
              {Base.encode16(Native.blake3_hash(bytes), case: :lower), bytes}
            end

          :atomics.put(counts, 1, 0)
          :atomics.put(counts, 2, 0)

          case mode do
            "single" ->
              for {hex, bytes} <- objects do
                case Req.head!(url <> "/" <> hex, auth: {:bearer, up}, retry: false).status do
                  204 ->
                    :ok

                  404 ->
                    %{status: 201, body: %{"blake3" => ^hex}} =
                      Req.put!(url, auth: {:bearer, up}, body: bytes, retry: false)
                end
              end

            batch when batch in ["batch", "checked"] ->
              file = Path.join(root, batch <> phase <> ".knf")
              {output, 0} = System.cmd(bin, ["create", tree, file])
              args = ["import", file, String.trim(output), base, ns, "2097152"]

              {args, credentials, count} =
                if batch == "checked" do
                  expected = %{"first" => 1000, "repeat" => 0, "change" => 1}
                  {args ++ ["--check"], [up, "\n", read, "\n"], expected[phase]}
                else
                  {args, [up, "\n"], 1000}
                end

              child = Port.open({:spawn_executable, bin}, [:binary, :exit_status, args: args])
              true = Port.command(child, credentials)
              report = Jason.decode!(collect(child, ""))
              ^count = report["uploaded"]
          end

          row = %{
            mode: mode,
            phase: phase,
            requests: :atomics.get(counts, 1),
            request_bytes: :atomics.get(counts, 2)
          }

          # Do not include independent verification reads in the transfer totals.
          for {hex, bytes} <- objects do
            %{status: 200, body: ^bytes} =
              Req.get!(url <> "/" <> hex, auth: {:bearer, read}, decode_body: false, retry: false)
          end

          IO.puts(Jason.encode!(row))
        end
      end

      run.("bench:single", "single")
      run.("bench:batch", "batch")
      run.("bench:checked", "checked")
    after
      Application.stop(:kitsunebi)
      File.rm_rf!(root)
    end
  end

  defp collect(child, acc) do
    receive do
      {^child, {:data, bytes}} -> collect(child, acc <> bytes)
      {^child, {:exit_status, 0}} -> String.trim(acc)
      {^child, {:exit_status, status}} -> raise "kn-pack failed #{status}"
    after
      120_000 -> raise "timeout"
    end
  end
end

ReleaseUploadBench.run()
