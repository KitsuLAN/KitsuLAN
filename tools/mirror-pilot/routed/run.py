# SPDX-License-Identifier: AGPL-3.0-or-later
"""Opt-in public delivery experiment. Requires the disposable Mix build and the Rust binaries."""
import argparse
import http.client
import http.server
import json
import os
from pathlib import Path
import random
import statistics
import subprocess
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
LOCAL = "127.0.0.1"
M = 1 << 20


class Relay(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        srv = self.server
        assert self.path.startswith("/v1/public/") and "Authorization" not in self.headers
        kind = "patch" if "/knd1/" in self.path else "catalog" if "/updates/" in self.path else "data"
        if srv.mode == "lan-outage" and kind == "data" and any(k == "data" for k, _, _ in srv.requests):
            srv.requests.append((kind, 503, 0))
            self.send_error(503)
            return
        if srv.mode == "queue":
            phase = int(srv.prefix.exists())
            srv.ranges[phase].append(self.headers["Range"])
        if srv.mode == "rate":
            srv.starts.append(time.monotonic())
        origin = http.client.HTTPConnection(LOCAL, srv.port, timeout=30)
        try:
            headers = {"Range": self.headers["Range"]} if "Range" in self.headers else {}
            origin.request("GET", self.path, headers=headers)
            response = origin.getresponse()
            body = response.read()
        finally:
            origin.close()
        if srv.mode.startswith("chain") and kind == "data" and not self.path.endswith("/verified"):
            kind = "manifest"
        second = srv.mode == "chain-corrupt" and any(k == "patch" for k, _, _ in srv.requests)
        if (srv.mode == "corrupt" or second) and kind == "patch":
            body = body[:-1] + bytes([body[-1] ^ 1])
        srv.requests.append((kind, response.status, len(body)))
        self.send_response_only(response.status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        start = time.monotonic()
        for offset in range(0, len(body), 65536):
            block = body[offset:offset+65536]
            if srv.speed:
                due = start + (offset+len(block))*8/(srv.speed*1_000_000)
                time.sleep(max(0, due-time.monotonic()))
            self.wfile.write(block)


def measure(srv, folder, binary, roots, mode, speed, count):
    srv.requests, srv.mode, srv.speed = [], mode, speed
    args = [binary, f"http://{LOCAL}:{srv.server_port}", *roots, mode, str(speed), str(count)]
    row = json.loads(subprocess.check_output(args, cwd=folder, timeout=60))
    kinds = [k for k, _, _ in srv.requests]
    row["responses"] = len(kinds)
    row["body_bytes"] = sum(n for _, _, n in srv.requests)
    print(json.dumps(row), flush=True)
    assert all(code in (200, 206) for _, code, _ in srv.requests)
    assert row["body_bytes"] == row["charged"] <= row["budget"]
    assert row["replans"] == int(mode == "gone")
    expected = {"budget": [], "corrupt": [], "writer": [1]}.get(mode, list(range(count)))
    assert row["published"] == expected
    assert kinds.count("catalog") == int(mode != "full")
    if mode == "budget":
        assert kinds == ["catalog"]
    elif mode == "gone":
        assert row["routes"] == ["Knd1", "Verified"] and "patch" not in kinds
    elif mode in ("knd1", "writer", "corrupt"):
        assert row["routes"] == ["Knd1"]
    if row["routes"] == ["Knd1"]:
        assert kinds == ["catalog", "patch"]
    if mode in ("auto", "full", "calibrated"):
        assert row["routes"] in (["Knd1"], ["Verified"])
    if mode == "full":
        assert row["routes"] == ["Verified"]
    return row


def experiment(folder, binary, srv, roots):
    rows = []
    for speed in (0, 100):
        modes = ["full", "knd1", "auto"]
        for _ in range(3):
            for mode in modes:
                rows.append(measure(srv, folder, binary, roots, mode, speed, 1))
            modes = modes[1:] + modes[:1]
    for mode in ("full", "knd1", "auto", "gone", "corrupt", "writer", "budget"):
        row = measure(srv, folder, binary, roots, mode, 100, 2)
        if mode in ("full", "knd1", "auto"):
            one = next(r for r in rows if r["mode"] == mode and r["mbps"] == 100)
            assert row["body_bytes"] == one["body_bytes"] and row["responses"] == one["responses"]
        rows.append(row)
    for speed in (0, 100):
        for mode in ("full", "knd1", "auto"):
            group = [r for r in rows if r["mode"] == mode and r["mbps"] == speed and r["consumers"] == 1]
            print(speed, mode, statistics.median(r["total_us"] for r in group)/1000, "ms")
    for _ in range(3):
        rows.append(measure(srv, folder, binary, roots, "calibrated", 0, 1))
    return rows


def check_tauri(srv, env):
    modes = ["rate", "queue", "auto", "corrupt", "cancel", "interrupt", "resume"]
    if env.get("KN_LAN_TEST_BIN"):
        modes[:0] = ["lan-rate", "lan-outage", "lan-fast", "lan-patch", "lan-origin"]
    if (Path(env["PILOT_DIR"])/"third").exists():
        modes += ["chain", "chain-other-path", "chain-corrupt", "chain-resume",
                  "chain-corrupt", "chain-damaged", "chain-corrupt", "chain-restart",
                  "chain-corrupt", "chain-cancel"]
    for mode in modes:
        if mode == "chain-damaged":
            checkpoint, = (Path(env["PILOT_DIR"])/"checkpoints").glob("*.chain/*.part")
            with checkpoint.open("r+b") as f:
                byte = f.read(1)[0]
                f.seek(0)
                f.write(bytes([byte ^ 1]))
        srv.requests, srv.mode, srv.speed = [], mode, 0
        srv.starts = []
        if mode == "queue":
            srv.prefix = Path(env["PILOT_DIR"])/"queue-prefix"
            srv.ranges = [[], []]
        subprocess.run(
            ["cargo", "test", "--offline", "--locked", "-p", "kitsulan-tauri",
             "releases::tests::public_node", "--", "--ignored", "--exact"],
            cwd=HERE.parents[2]/"clients", check=True,
            env=dict(env, PILOT_BASE=f"http://{LOCAL}:{srv.server_port}", PILOT_MODE=mode))
        kinds = [kind for kind, _, _ in srv.requests]
        if mode == "rate":
            assert kinds and set(kinds) == {"data"}
            span = srv.starts[-1] - srv.starts[0]
            print("4 MiB/s", len(kinds), span, flush=True)
            assert span >= 3.5
            continue
        if mode == "lan-rate":
            assert not kinds
            continue
        if mode.startswith("lan-"):
            assert "catalog" in kinds
            assert ("data" in kinds) == (mode in ("lan-origin", "lan-outage"))
            assert ("patch" in kinds) == (mode == "lan-patch")
            if mode == "lan-outage":
                assert any(status == 503 for _, status, _ in srv.requests)
            print(mode, srv.requests[:3], flush=True)
            continue
        if mode.startswith("chain"):
            print(mode, srv.requests[:7], flush=True)
            if mode == "chain-cancel":
                assert not kinds
                continue
            assert kinds.count("manifest") == 1
            assert ("catalog", 404) in [(k, code) for k, code, _ in srv.requests]
            if mode == "chain-other-path":
                assert "data" in kinds and "patch" not in kinds
            else:
                assert kinds.count("patch") == (1 if mode == "chain-resume" else 2)
                assert "data" not in kinds
            continue
        if mode == "queue":
            assert kinds and set(kinds) == {"data"}
            received = sum(n for _, _, n in srv.requests)
            size = 16*M + 65536
            prefix = int(srv.prefix.read_text())
            def spans(start, stop):
                return [f"bytes={pos}-{min(size, pos+M)-1}" for pos in range(start, stop, M)]
            # The SDK can have one response in progress when paused. Only
            # complete, tagged blocks survive. Check every resumed Range.
            before, after = srv.ranges
            print("pause/resume", prefix, received, before[-1], after[0], flush=True)
            assert before in (spans(0, prefix), spans(0, prefix+M)), before
            assert after == spans(prefix, size), after
            assert size <= received < size + M + M//2, received
            continue
        if mode in ("cancel", "interrupt", "resume"):
            assert kinds and set(kinds) == {"data"}
            if mode == "resume":
                saved = int((Path(env["PILOT_DIR"])/"saved-length").read_text())
                received = sum(n for _, _, n in srv.requests)
                remaining = 16*M + 65536 - saved
                assert remaining <= received < remaining + M//2, (saved, received)
                print("resume", saved, received, flush=True)
            continue
        assert "patch" in kinds and ("data" in kinds) == (mode == "auto")
        assert all(code in (200, 206) for _, code, _ in srv.requests)
        print(mode, [(k, n) for k, _, n in srv.requests if k != "data"], flush=True)


def write_fixture(folder):
    rng = random.Random(307)
    old = rng.randbytes(16*M)
    (folder/"old").write_bytes(old)
    (folder/"new").write_bytes(old[:4*M]+rng.randbytes(65536)+old[4*M:])


def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    parser = argparse.ArgumentParser()
    parser.add_argument("--tauri", action="store_true")
    tauri = parser.parse_args().tauri
    root = Path(os.environ["PILOT_TMP"]).resolve()
    binary = root/"target/release/kitsulan-routed-pilot"
    worker = root/"sdk/http/target/release/kn-update-worker"
    assert worker.is_file() and (tauri or binary.is_file())
    with tempfile.TemporaryDirectory(dir=root) as work, http.server.HTTPServer((LOCAL, 0), Relay) as srv:
        folder = Path(work)
        write_fixture(folder)
        if tauri:
            middle = (folder/"new").read_bytes()
            (folder/"third").write_bytes(middle[:8*M] + random.Random(308).randbytes(65536) + middle[8*M:])
        env = {k:v for k,v in os.environ.items() if not k.startswith(("KITSULAN_", "KITSUNEBI_"))}
        env.update(MIX_ENV="test", PILOT_DIR=work, PILOT_WORKER=str(worker))
        proc = subprocess.Popen(["mix","run","--no-start","--no-compile",str(HERE/"node.exs")],
                                env=env, cwd=root/"node", text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        try:
            for line in proc.stdout:
                if line.startswith("READY "):
                    _, port, *roots = line.split()
                    break
                print(line.rstrip())
            else:
                raise RuntimeError("Node startup failed")
            srv.port = int(port)
            threading.Thread(target=srv.serve_forever, daemon=True).start()
            try:
                if tauri:
                    check_tauri(srv, env)
                else:
                    rows = experiment(folder,binary,srv,roots)
            finally:
                srv.shutdown()
        finally:
            proc.stdin.close()
            try:
                proc.wait(15)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        assert proc.returncode == 0
    if tauri:
        return
    (root/"summary.json").write_text(json.dumps(rows, indent=2)+"\n")


if __name__ == "__main__":
    main()
