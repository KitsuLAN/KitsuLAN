"""Destructive restore drill confined to temporary directories and throwaway containers."""
from contextlib import ExitStack
from pathlib import Path
import json
import http.client
import os
import re
import secrets
import subprocess as sp
import sys
import tempfile
import time

SCRIPTS = Path(__file__).resolve().parent / "backup"
NODE = Path(os.environ.get("TEST_KITSUNEBI", SCRIPTS.parents[2] / "kitsunebi")).resolve()
IMAGE = os.environ.get("TEST_BACKUP_IMAGE", "kitsulan-fresh-backup:latest")
CORE = os.environ.get("TEST_CORE_IMAGE", "kitsulan-fresh-core:latest")
POSTGRES = os.environ.get("TEST_POSTGRES_IMAGE", "kitsulan-fresh-postgres:latest")


def docker(*args, env=None, fail=None):
    cmd = ["docker", *args]
    p = sp.run(cmd, text=True, capture_output=True, timeout=180, env=env)
    if fail:
        assert p.returncode and fail in p.stdout + p.stderr, (p.stdout, p.stderr)
    elif p.returncode:
        raise RuntimeError(p.stdout[-900:] + p.stderr[-900:])
    return p.stdout.strip()


def issue_passes(core, req, digest):
    """Exercise both revocation boundaries against a live web seed."""
    assert re.fullmatch("[a-f0-9]{64}", digest)
    expr = """
    alias Kitsulan.Files
    ns = "demo"
    resource = "blake3:DIGEST"
    now = System.system_time(:second)
    base = %{"namespace" => ns, "iat" => now, "exp" => now + 600,
             "sub" => Files.swarm_subject(ns, 1)}
    sign = fn fields -> Files.sign(Map.merge(base, fields)) end
    grant = fn epoch, serial ->
      sign.(%{"epoch" => epoch, "serial" => serial, "resource" => resource,
              "action" => "cas:swarm4",
              "source" => Kitsulan.Instance.Key.swarm_alias(:resource, resource, 1)})
    end
    IO.puts(Jason.encode!([grant.(0, 1), grant.(1, 1), grant.(1, 2),
      sign.(%{"action" => "cas:revoke_swarm", "epoch" => 1}),
      sign.(%{"action" => "cas:swarm_state", "epoch" => 1, "serial" => 2,
              "resource" => resource, "seq" => 2, "blocked" => false})]))
    """.replace("DIGEST", digest)
    tokens = json.loads(docker("exec", core, "kitsulan", "rpc", expr).splitlines()[-1])
    keys = []
    for i, token in enumerate(tokens[:3]):
        key = json.loads(req({"jwt": token}, "jwt", "/v1/ns/demo/key", "POST"))["key"]
        check_seed(req, digest, key, 200)
        keys.append(key)
        if i < 2:
            req({"jwt": tokens[3+i]}, "jwt", "/v1/ns/demo/swarm/revoke", "POST")
    return keys


def check_seed(req, digest, key, expected):
    try:
        body = req({"none": ""}, "none", f"/v1/ns/demo/swarm/{key}/blob/{digest}", expected=expected)
    except AssertionError:
        raise RuntimeError(f"Unexpected web seed response, expected {expected}") from None
    if expected == 200:
        assert body == b"KitsuLAN"


def check_passes(req, digest, keys):
    for key, expected in zip(keys, (403, 403, 200), strict=True):
        check_seed(req, digest, key, expected)


def drill(stack, root, trial):
    name = "drill-" + secrets.token_hex(6)
    network = docker("network", "create", name)
    stack.callback(docker, "network", "rm", network)

    def start(*args, env=None):
        cid = docker("run", "-d", "--network", network, *args, env=env)
        stack.callback(docker, "rm", "-fv", cid)
        return cid

    cfg = root / "garage.toml"
    cfg.write_text(f'''metadata_dir = "/tmp/meta"
data_dir = "/tmp/data"
db_engine = "sqlite"
replication_factor = 1
rpc_bind_addr = "127.0.0.1:3901"
rpc_public_addr = "127.0.0.1:3901"
rpc_secret = "{secrets.token_hex(32)}"
[s3_api]
s3_region = "garage"
api_bind_addr = "0.0.0.0:3900"
''')
    garage = start("--network-alias", "garage", "-p", "127.0.0.1::3900",
                   "-v", f"{cfg}:/etc/garage.toml:ro", "dxflrs/garage:v2.5.0")

    def cli(*args):
        return docker("exec", garage, "/garage", *args)

    for _ in range(60):
        try:
            match = re.search(r"(?m)^[0-9a-f]{16}", cli("status"))
            if match:
                break
        except RuntimeError:
            pass
        time.sleep(.25)
    else:
        raise RuntimeError("Garage not ready")
    cli("layout", "assign", "-z", "test", "-c", "1G", match[0])
    cli("layout", "apply", "--version", "1")
    out = cli("key", "create", "trial")
    key = re.search(r"GK[0-9a-f]{24}", out)[0]
    secret = re.search(r"(?i)secret key:\s*([0-9a-f]{64})", out)[1]
    for bucket in ("source", "replica", "replacement", "restic"):
        cli("bucket", "create", bucket)
        cli("bucket", "allow", "--read", "--write", "--key", key, bucket)
    port = docker("port", garage, "3900/tcp").split(":")[-1]
    revision = secrets.token_hex(20)
    password = secrets.token_hex(20)
    settings = dict(POSTGRES_USER="kitsulan", POSTGRES_PASSWORD=password, PGUSER="kitsulan",
                    PGDATABASE="kitsulan", PGPASSWORD=password, RESTIC_PASSWORD=secrets.token_hex(24),
                    BACKUP_CLIENT_DIR="./web/" + revision, AWS_ACCESS_KEY_ID=key,
                    AWS_SECRET_ACCESS_KEY=secret, AWS_DEFAULT_REGION="garage",
                    RESTIC_REPOSITORY="s3:http://garage:3900/restic/repo",
                    KITSUNEBI_S3_ACCESS_KEY_ID=key, KITSUNEBI_S3_SECRET_ACCESS_KEY=secret,
                    KITSUNEBI_S3_ENDPOINT="http://garage:3900", KITSUNEBI_S3_REGION="garage",
                    KITSUNEBI_S3_PREFIX="node", BACKUP_S3_MIRROR="kitsunebi:replica/node")
    trial.ENV.update(TRIAL_ISSUER=str(root / "issuer"), TRIAL_ENDPOINT="http://127.0.0.1:" + port, TRIAL_KEY=key, TRIAL_SECRET=secret)
    base_mix = trial.MIX.copy()
    trial.MIX.extend(["-e", """
      Application.put_env(:kitsunebi,:trusted_issuers_file,System.fetch_env!("TRIAL_ISSUER"))
      Application.put_env(:kitsunebi,:s3,endpoint: System.fetch_env!("TRIAL_ENDPOINT"),
        access_key_id: System.fetch_env!("TRIAL_KEY"),secret_access_key: System.fetch_env!("TRIAL_SECRET"),
        region: "garage",bucket: System.fetch_env!("TRIAL_BUCKET"),prefix: "node")
      Code.require_file("examples/isolation_node.exs")
    """])

    def database(bucket, path):
        host = "pg-" + bucket
        volume = docker("volume", "create")
        stack.callback(docker, "volume", "rm", volume)
        env = dict(settings, KITSUNEBI_S3_BUCKET=bucket, PGHOST=host, POSTGRES_DB="kitsulan",
                   POSTGRES_APP_PASSWORD=password)
        start("--network-alias", host, "-e", "POSTGRES_DB", "-e", "POSTGRES_USER",
              "-e", "POSTGRES_PASSWORD", "-e", "POSTGRES_APP_PASSWORD", POSTGRES, env=dict(os.environ, **env))
        cid = start(*(x for k in env for x in ("-e", k)), "-v", f"{path}:/kitsunebi",
                    "-v", volume + ":/core", IMAGE, "sleep", "infinity", env=dict(os.environ, **env))
        if "TEST_BACKUP_IMAGE" not in os.environ:
            docker("cp", str(SCRIPTS) + "/.", cid + ":/usr/local/bin/")
        def run(*cmd, **kw):
            return docker("exec", cid, *cmd, **kw)
        run("sh", "-ec", "mkdir -p /core; chmod +x /usr/local/bin/*restore*.sh")
        def start_core():
            params = dict(DATABASE_URL=f"ecto://kitsulan_app:{password}@{host}/kitsulan",
                          MIGRATION_DATABASE_URL=f"ecto://kitsulan:{password}@{host}/kitsulan",
                          KITSULAN_TIME_SOURCES="off", PHX_HOST="localhost", KITSULAN_NODE_ID="0")
            core = start("-v", volume + ":/data", *(x for k in params for x in ("-e", k)),
                         CORE, env=dict(os.environ, **params))
            for _ in range(120):
                try:
                    docker("exec", core, "curl", "-fsS", "http://localhost:4000/health")
                    break
                except RuntimeError:
                    time.sleep(.35)
            else:
                raise RuntimeError("Core health failed")
            expr = """now=System.system_time(:second)
            fields=%{"namespace"=>"demo","iat"=>now,"exp"=>now+300}
            IO.puts(Jason.encode!(%{issuer: Kitsulan.Files.issuer(),
              upload: Kitsulan.Files.sign(Map.merge(fields,%{"action"=>"cas:upload","max_bytes"=>1000})),
              read: Kitsulan.Files.sign(Map.merge(fields,%{"action"=>"cas:download","resource"=>"*"}))}))"""
            return core, json.loads(docker("exec", core, "/app/bin/kitsulan", "rpc", expr).splitlines()[-1])

        for _ in range(80):
            try:
                run("psql", "-XAtc", "SELECT 1")
                return run, start_core
            except RuntimeError:
                time.sleep(.2)
        raise RuntimeError("Postgres not ready")

    live, restored = root / "live", root / "restored"
    live.mkdir()
    restored.mkdir()
    source, boot = database("source", live)
    source("chown", "65534:65534", "/core")
    original_core, original = boot()
    (root / "issuer").write_text(original["issuer"])
    source("psql", "-v", "ON_ERROR_STOP=1", "-c",
           "INSERT INTO users(id,username,inserted_at,updated_at) VALUES (1,'alpha',now(),now()),(2,'beta',now(),now())")
    migrations = source("psql", "-XAtc", "SELECT count(*) FROM schema_migrations")
    print("OK: KitsuLAN core, migrations", migrations, flush=True)
    trial.ENV["TRIAL_BUCKET"] = "source"
    with trial.node(live) as (_, req, users):
        attachment = trial.upload(req, {"cas:upload": original["upload"]}, b"KitsuLAN")
        passes = issue_passes(original_core, req, attachment)
        check_passes(req, attachment, passes)
        data = os.urandom(1200000)
        private = []
        for u, payload in zip(users, [os.urandom(800000), b"B only"]):
            u["short"] = json.loads(req(u, "cas:download", "/v1/ns/demo/key", "POST"))["key"]
            shared = (trial.upload(req, u, data), data)
            private.append((trial.upload(req, u, payload), payload))
        trial.check(req, users, shared, private)
        totals = [trial.usage(req, u, "traffic") for u in users]
        source("backup.sh", "--quick")
        source("restic", "check", "--read-data")
        source("restore-check.sh")
        print("OK: live Kitsunebi, Postgres, Restic --read-data, temporary database", flush=True)

    cli("bucket", "deny", "--read", "--write", "--key", key, "source")
    snapshot = json.loads(source("restic", "snapshots", "--json"))[0]["id"]
    target, reboot = database("replacement", restored)
    target("sh", "-ec", "touch /core/sentinel; mkdir /kitsunebi/cache")
    target("restore.sh", "--yes", fail="шарда S3")
    target("test", "-f", "/core/sentinel")
    target("mirror-restore.sh", "--yes")
    # Inject a broken format 2 snapshot into the disposable repository.
    target("sh", "-ec", "mkdir -p /work; restic restore latest --target /tmp/incomplete; "
           "cd /tmp/incomplete; rm work/kitsunebi-traffic.sqlite3; "
           "restic backup --tag kitsulan --host kitsulan core work kitsunebi/shards")
    target("restore.sh", "--legacy", "--yes", fail="kitsunebi-traffic.sqlite3")
    target("test", "-f", "/core/sentinel")
    target("env", "RECOVERY_REVISION=" + revision, "restore.sh", snapshot, "--yes")
    assert target("psql", "-XAtc", "SELECT sum(id) FROM users") == "3"
    assert target("stat", "-c", "%a", "/kitsunebi/node_key") == "600"
    assert not (restored / "cache").exists()
    assert target("psql", "-XAtc", "SELECT count(*) FROM schema_migrations") == migrations
    _, recovered = reboot()
    assert recovered["issuer"] == original["issuer"]
    trial.ENV["TRIAL_BUCKET"] = "replacement"
    with trial.node(restored, [u["issuer"] for u in users]) as (_, req, _):
        assert req(recovered, "read", trial.BLOB + "/" + attachment) == b"KitsuLAN"
        check_passes(req, attachment, passes)
        print("OK: v4 web seed preserved, epoch and serial revocations enforced", flush=True)
        assert [trial.usage(req, u, "traffic") for u in users] == totals
        trial.check(req, users, shared, private)
        req(users[0], "cas:upload", trial.BLOB, "PUT", b"over", 507)
        trial.upload(req, users[1], b"new data")
    print("OK: missing shard and missing traffic DB rejected, mirror, identity, quota, cold reads and writes", flush=True)

    image = os.environ.get("TEST_NODE_IMAGE")
    if image:
        # Use the release entry point, including Litestream, with the restored
        # database and a cold cache. Give uid 999 a disposable Linux volume.
        volume = docker("volume", "create")
        stack.callback(docker, "volume", "rm", volume)
        docker("run", "--rm", "-v", volume + ":/data", "-v", f"{restored}:/src:ro", IMAGE,
               "sh", "-ec", "cp -a /src/. /data/; rm -rf /data/cache; chown -R 999:999 /data")
        params = {k: v for k, v in settings.items() if k.startswith("KITSUNEBI_S3_")}
        params.update(KITSUNEBI_S3_BUCKET="replacement", KITSUNEBI_TRUSTED_ISSUERS=recovered["issuer"])
        release = start("-v", volume + ":/data", "-p", "127.0.0.1::4200",
                        *(x for k in params for x in ("-e", k)), image, env=dict(os.environ, **params))
        port = int(docker("port", release, "4200/tcp").split(":")[-1])
        for _ in range(60):
            conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            try:
                conn.request("GET", trial.BLOB + "/" + attachment,
                             headers={"Kitsunebi-Passport": recovered["read"]})
                res = conn.getresponse()
                assert res.status == 200 and res.read() == b"KitsuLAN", res.status
                break
            except (OSError, http.client.RemoteDisconnected):
                time.sleep(.25)
            finally:
                conn.close()
        else:
            raise RuntimeError("release startup failed")
        docker("stop", "-t", "30", release)
        print("OK: production release with Litestream reads restored attachment", flush=True)

    old_image = os.environ.get("TEST_LEGACY_IMAGE")
    if old_image:
        legacy = root / "legacy"
        legacy.mkdir()
        old = start("--entrypoint", "/app/bin/kitsunebi", "-e", "TEST_OWNER=" + original["issuer"],
                    old_image, "eval", """
          {:ok,_}=Application.ensure_all_started(:kitsunebi)
          [[14]]=Kitsunebi.Index.query("PRAGMA user_version")
          ns=Kitsunebi.Index.ns_key(System.fetch_env!("TEST_OWNER"),"demo")
          {:ok,up}=Kitsunebi.Store.feed(Kitsunebi.Store.upload(ns,100),"legacy")
          {:ok,%{hash: hash}}=Kitsunebi.Store.finish(up)
          {:ok,_}=Kitsunebi.Store.ref(ns,hash)
          Application.stop(:kitsunebi)
          IO.puts("FILE " <> Base.encode16(hash,case: :lower))
        """)
        assert docker("wait", old) == "0"
        digest = re.search(r"FILE ([0-9a-f]{64})", docker("logs", old))[1]
        docker("cp", old + ":/data/.", str(legacy))
        old_target, _ = database("legacy", legacy)
        old_target("sh", "-ec", """
          mkdir -p /work /core
          restic restore "$1" --target /tmp/saved --include /core --include /work/postgres.dump
          cp -a /tmp/saved/core/. /core/
          cp /tmp/saved/work/postgres.dump /work/
          sqlite3 /kitsunebi/index.sqlite3 ".backup /work/kitsunebi-index.sqlite3"
          restic backup --tag kitsulan --host kitsulan /core /work /kitsunebi/shards
          mv /kitsunebi/shards /kitsunebi/previous
        """, "sh", snapshot)
        old_target("restore.sh", "--yes", fail="--legacy")
        old_target("restore.sh", "--yes", "--legacy")
        trial.MIX[:] = base_mix
        with trial.node(legacy, [original["issuer"]]) as (_, req, _):
            assert req(recovered, "read", trial.BLOB + "/" + digest) == b"legacy"
        print("OK: schema 14 requires explicit legacy restore, local file read after migration")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("enable assertions")
    sys.path.insert(0, str(NODE / "examples"))
    import isolation_test as trial
    os.chdir(NODE)
    with tempfile.TemporaryDirectory() as tmp, ExitStack() as stack:
        drill(stack, Path(tmp), trial)
