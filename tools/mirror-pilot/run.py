# SPDX-License-Identifier: AGPL-3.0-or-later
"""Run only with an isolated KitsuLAN test database and disposable Kitsunebi data."""
import contextlib
import http.client
import http.server
import json
import os
from pathlib import Path
import random
import shutil
import statistics
import subprocess
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
CORE = HERE.parents[1] / "services/core"
NODE = Path(os.environ["PILOT_NODE"]).resolve()
PUBLISH_ONLY = os.getenv("PILOT_PUBLISH_ONLY") == "1"
WORKER = HERE/"worker.py" if PUBLISH_ONLY else Path(os.environ["PILOT_WORKER"]).resolve()
if not __debug__ or not WORKER.is_file() or not 1024 < int(os.environ["KITSULAN_PG_PORT"]) < 65536:
    raise SystemExit("Require assertions, a built worker and a disposable test database")
PROFILE = os.getenv("PILOT_PROFILE") == "1"
APPLY_ONLY = os.getenv("PILOT_APPLY_ONLY") == "1"
DIR = Path(tempfile.mkdtemp(prefix="kl-pilot-", dir=os.environ.get("PILOT_TMP")))
print(DIR, flush=True)
# Do not inherit host-specific storage, peer addresses, telemetry or publisher credentials.
ENV = {k: v for k, v in os.environ.items() if not k.startswith(("KITSUNEBI_", "KITSULAN_"))}
ENV.update(MIX_ENV="test", PILOT_DIR=str(DIR), PILOT_WORKER=str(WORKER),
           PILOT_BINARY=str(WORKER), KITSULAN_PG_PORT=os.environ["KITSULAN_PG_PORT"])
LOCAL = "127.0.0.1"


def get(port, path):
    with contextlib.closing(http.client.HTTPConnection(LOCAL, port, timeout=30)) as conn:
        conn.request("GET", path)
        res = conn.getresponse()
        return res.status, res.read()


class Relay(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        srv = self.server
        path = self.path
        patch = "/knd1/" in path
        if srv.mode == "legacy" and path == "/v1/features/updates":
            status, body = 404, b""
        elif srv.mode == "outage" and (patch or path == srv.target):
            status, body = 503, b""
        else:
            status, body = get(srv.origin, path)
        if patch and srv.mode == "corrupt" and body:
            body = body[:-1] + bytes([body[-1] ^ 1])
        self.send_response_only(status)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.send_header("Content-Type", "application/octet-stream")
        self.end_headers()
        srv.requests.append((path, status, len(body)))
        if srv.mbps:
            start = time.monotonic()
            for offset in range(0, len(body), 65536):
                block = body[offset:offset+65536]
                due = start + (offset+len(block))*8/(srv.mbps*1_000_000)
                time.sleep(max(0, due-time.monotonic()))
                self.wfile.write(block)
        else:
            self.wfile.write(body)


@contextlib.contextmanager
def node(role, source=""):
    env = dict(ENV, PILOT_ROLE=role, PILOT_SOURCE=source)
    if role == "origin" or PROFILE:
        env["PILOT_WORKER"] = str(HERE/"worker.py")
    if role.startswith("full-"):
        env["PILOT_WORKER"] = str(DIR/"disabled-worker")
    if role == "broken":
        env["PILOT_WORKER"] = shutil.which("false") or "/usr/bin/false"
    if APPLY_ONLY and role != "origin" and not role.startswith("full-"):
        env.update(KITSUNEBI_UPDATE_WORKER=env["PILOT_WORKER"], KITSUNEBI_UPDATE_MIRROR="apply-only")
    if role not in ("origin", "seed"):
        shutil.copytree(DIR / "seed", DIR / role)
    with (DIR / (role + ".log")).open("w") as log:
        proc = subprocess.Popen(["mix", "run", "--no-compile", "--no-start", str(HERE / "node.exs")],
                                env=env, cwd=NODE, text=True, stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

        def ask(cmd=None):
            if cmd:
                print(cmd, file=proc.stdin, flush=True)
            for line in proc.stdout:
                if line.startswith("PILOT "):
                    return json.loads(line[6:])
                print(line, file=log, end="", flush=True)
            raise RuntimeError(f"see {log.name}")

        try:
            yield ask()["port"], ask
        finally:
            if proc.poll() is None:
                print("stop", file=proc.stdin, flush=True)
                try:
                    proc.wait(10)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()


def wait_file(name, proc):
    for _ in range(600):
        if (DIR / name).exists():
            return json.loads((DIR / name).read_bytes())
        if proc.poll() is not None:
            break
        time.sleep(.1)
    raise RuntimeError("see publisher.log")


def check(port, result, version):
    assert result["seq"] == version, result
    expected = json.loads((DIR / f"v{version}").read_bytes())["files"]
    status, data = get(port, "/v1/public/" + result["manifest"])
    assert status == 200
    files = json.loads(data)["files"]
    assert len(files) == len(expected)
    assert {f["path"]: f["blake3"] for f in files} == expected
    for path, digest in expected.items():
        name = f"pack{version}" if path.endswith(".pak") else "obsolete" if path == "obsolete.dat" else "shared"
        assert get(port, "/v1/public/" + digest) == (200, (DIR / name).read_bytes()), name


def measure(srv, port, ask, mode, seq):
    srv.requests = []
    srv.mode = mode
    result = ask("sync")
    # Older mirrors schedule a separate generation job after Release.put.
    start = time.monotonic()
    for _ in range(500):
        state = ask("status")
        if not state["busy"]:
            break
        time.sleep(.01)
    assert not state["busy"]
    idle_ms = (time.monotonic() - start) * 1000
    check(port, result, seq)
    calls = srv.requests
    patch = [s for p, s, _ in calls if "/knd1/" in p]
    full = [s for p, s, _ in calls if p == srv.target]
    row = dict(mode=mode, seq=seq, requests=len(calls), body_bytes=sum(n for _, _, n in calls),
               ms=result["us"]/1000, cpu_ms=result["cpu_ms"], patch=patch, full=full)
    row.update(mbps=srv.mbps, tail_ms=round(idle_ms, 2), background=state["last"])
    if APPLY_ONLY:
        assert ask("artifacts")["artifacts"] == [], mode
        row["mirror_artifacts"] = 0
    worker = DIR / (mode+".apply.worker")
    if worker.exists():
        row["worker"] = json.loads(worker.read_text())
    shared = json.loads((DIR/"v1").read_bytes())["files"]["a.dat"]
    assert not any(path.endswith(shared) for path, _, _ in calls)
    if mode.startswith("delta-"):
        assert not list((DIR / mode / "update-work").glob("job-*"))
        row["catalog"] = get(port, srv.catalog)[0]
        artifacts = ask("artifacts")["artifacts"]
        row["unusable_bytes"] = sum(size for a, b, _, size in artifacts if not a or not b)
        if row["unusable_bytes"]:
            assert row["catalog"] == 404
    print(json.dumps(row), flush=True)
    with (DIR/"report.jsonl").open("a") as out:
        print(json.dumps(dict(row, calls=calls)), file=out)
    return row


def run(origin, status, srv):
    srv.mbps = 0
    srv.origin, srv.mode, srv.requests = origin, "seed", []
    source = f"http://{LOCAL}:{srv.server_port}"
    with (DIR/"publisher.log").open("w") as log:
        proc = subprocess.Popen(["mix", "test", str(HERE/"publish_test.exs")],
                                cwd=CORE, env=dict(ENV, PILOT_PORT=str(origin)), stdout=log,
                                stderr=subprocess.STDOUT)
        try:
            first = wait_file("v1", proc)
            with node("seed", source) as (port, ask):
                check(port, ask("sync"), 1)
            (DIR/"next").touch()
            second = wait_file("v2", proc)
            srv.target = "/v1/public/" + second["files"]["mods/game.pak"]
            catalog = srv.catalog = srv.target + "/updates/" + first["files"]["mods/game.pak"]
            for _ in range(100):
                if (DIR/"generating").exists():
                    break
                time.sleep(.05)
            assert (DIR/"generating").exists()
            with node("early", source) as (port, ask):
                row = measure(srv, port, ask, "early", 2)
                assert row["full"] == [200] and (catalog, 404) in [(p,s) for p,s,_ in srv.requests]
            (DIR/"generate").touch()
            for _ in range(300):
                if not status("status")["busy"]:
                    break
                time.sleep(.1)
            code, raw = get(origin, catalog)
            assert code == 200 and "knd1" in json.loads(raw)["artifacts"]
            print("catalog", len(raw), "generation", (DIR/"origin.delta.worker").read_text(), flush=True)
            print("origin", status("artifacts"), flush=True)
            for srv.mbps in (0, 100):
                for i in range(3):
                    modes = ("full", "delta") if i%2 == 0 else ("delta", "full")
                    for kind in modes:
                        mode = f"{kind}-{srv.mbps}-{i}"
                        with node(mode, source) as (port, ask):
                            row = measure(srv, port, ask, mode, 2)
                            if kind == "delta":
                                assert row["patch"] == [200] and not row["full"]
                                if PROFILE:
                                    assert row["worker"]["exit"] == 0
                            else:
                                assert row["full"] == [200] and not row["patch"]
            srv.mbps = 0
            for mode in ["legacy", "corrupt", "broken", "outage"]:
                with node(mode, source) as (port, ask):
                    row = measure(srv, port, ask, mode, 1 if mode == "outage" else 2)
                    if mode == "outage":
                        assert row["patch"] == row["full"] == [503]
                        retry = measure(srv, port, ask, "retry", 2)
                        assert retry["patch"] == [200] and not retry["full"]
                        (DIR/"withdraw").touch()
                        assert proc.wait(20) == 0
                        end = ask("sync")
                        assert end["seq"] == 3 and end["manifest"] is None
                        assert get(port, srv.target)[0] == 404
                        print("Withdrawn pointer verified, previous public URL returned 404", flush=True)
                    else:
                        assert row["full"] == [200]
                        assert row["patch"] == ([] if mode == "legacy" else [200])
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.wait()


if __name__ == "__main__":
    if PUBLISH_ONLY:
        with node("origin") as (origin, _), (DIR/"publisher.log").open("w") as log:
            subprocess.run(["mix", "test", str(HERE/"publish_test.exs")], cwd=CORE,
                           env=dict(ENV, PILOT_PORT=str(origin)), stdout=log,
                           stderr=subprocess.STDOUT, check=True, timeout=150)
        for line in (DIR/"publisher.log").read_text().splitlines():
            if "PUBLISHED " in line:
                print(line[line.index("PUBLISHED "):])
        raise SystemExit(0)

    rng = random.Random(307)
    base = rng.randbytes(16 << 20)
    (DIR/"pack1").write_bytes(base)
    (DIR/"pack2").write_bytes(base[:4<<20] + rng.randbytes(65536) + base[4<<20:])
    (DIR/"shared").write_bytes(rng.randbytes(1 << 20))
    (DIR/"obsolete").write_bytes(rng.randbytes(65536))
    with node("origin") as (origin, status), http.server.HTTPServer((LOCAL, 0), Relay) as srv:
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        try:
            run(origin, status, srv)
        finally:
            srv.shutdown()
    rows = [json.loads(line) for line in (DIR/"report.jsonl").read_text().splitlines()]
    summary = [{k: v for k, v in row.items() if k != "calls"} for row in rows]
    (DIR/"summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    for speed in (0, 100):
        for kind in ("full", "delta"):
            group = [r for r in rows if r["mode"].startswith(f"{kind}-{speed}-")]
            print(kind, speed, {k: statistics.median(r[k] for r in group)
                               for k in ("body_bytes", "ms", "cpu_ms")})
