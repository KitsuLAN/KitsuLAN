#!/bin/sh
# А8. Только одноразовый контейнер без сети и томов установленного сервера.
set -eu
image=${1:-$(docker compose -f "$(dirname "$0")/compose.yaml" images -q kitsunebi)}
[ -n "$image" ] || { echo "Передайте имя локального образа Kitsunebi" >&2; exit 1; }
docker run --rm --pull never --network none --tmpfs /data:size=64m,uid=999,gid=999 \
  -e KITSUNEBI_DISK_RESERVE_BYTES=16777216 --entrypoint /app/bin/kitsunebi "$image" eval '
  {:ok, _} = Application.ensure_all_started(:kitsunebi)
  alias Kitsunebi.{Native, Passport, Retention}
  alias Kitsunebi.HTTP.Router
  mib = 1024 * 1024
  {total, _} = Native.disk_space("/data")
  true = total == 64 * mib and Retention.reserve(total) == 16 * mib
  {public, private} = :crypto.generate_key(:eddsa, :ed25519)
  issuer = Passport.issuer(public)
  Application.put_env(:kitsunebi, :trusted_issuers, [issuer])
  upload = fn ->
    now = System.system_time(:second)
    ns = "kitsulan:guild:1"
    token = Passport.sign(%{"iss" => issuer, "sub" => "core", "namespace" => ns,
      "iat" => now, "exp" => now + 60, "action" => "cas:upload", "max_bytes" => 4 * mib}, private)
    Plug.Test.conn(:put, "/v1/ns/#{ns}/blob", :crypto.strong_rand_bytes(4 * mib))
    |> Plug.Conn.put_req_header("authorization", "Bearer " <> token)
    |> Router.call(Router.init([]))
    |> Map.fetch!(:status)
  end
  201 = upload.()
  {_, free} = Native.disk_space("/data")
  File.write!("/data/filler", :binary.copy(<<0>>, free - 18 * mib))
  507 = upload.()
  {_, left} = Native.disk_space("/data")
  true = left >= 16 * mib
  File.rm!("/data/filler")
  201 = upload.()
  IO.puts("А8 — загрузка 201 → 507 → 201, резерв 16 МиБ сохранён")
'
