# SPDX-License-Identifier: AGPL-3.0-or-later
"""Run the Tauri example against a disposable local Kitsunebi container."""
import http.client
import http.server
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import threading
import time

FIXTURE = """
alias Kitsunebi.{Store,Index,Passport}
{pub,_} = :crypto.generate_key(:eddsa,:ed25519)
issuer = Passport.issuer(pub)
Application.put_env(:kitsunebi,:trusted_issuers,[issuer])
name = "public:pilot"
ns = Index.ns_key(issuer,name)
:ok = Store.set_public(ns,issuer,name,true)
data = :crypto.strong_rand_bytes(4195035)
{:ok,u} = Store.feed(Store.upload(ns,byte_size(data)),data)
{:ok,%{hash: hash}} = Store.finish(u)
{:ok,_} = Store.ref(ns,hash)
IO.puts(Base.encode16(hash,case: :lower))
"""


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True, timeout=60).strip()


class Relay(http.server.BaseHTTPRequestHandler):
    """Simulate 10 Mbit/s for one HTTP source, optionally damage verified data."""

    def log_message(self, *args):
        pass

    def do_POST(self):
        assert self.path.endswith("/pairs")
        self.do_GET()

    def do_GET(self):
        feature = self.path == "/v1/features/pairs"
        assert (feature or self.path.startswith("/v1/public/")) and not self.headers.get("Authorization")
        conn = http.client.HTTPConnection(self.server.origin, timeout=10)
        try:
            headers = {"Range": self.headers["Range"]} if "Range" in self.headers else {}
            data = self.rfile.read(int(self.headers["Content-Length"])) if self.command == "POST" else None
            if data:
                headers["Content-Type"] = self.headers.get("Content-Type","application/octet-stream")
            conn.request(self.command, self.path, body=data, headers=headers)
            res = conn.getresponse()
            body = res.read()
        finally:
            conn.close()
        if self.server.damage and self.path.endswith("/verified") and body:
            body = body[:-1] + bytes([body[-1] ^ 1])
        self.send_response_only(res.status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if not feature:
            self.server.transferred += len(body)
        if not self.server.damage:
            time.sleep(len(body) * 8 / 10_000_000)
        self.wfile.write(body)


def run(image, binary):
    if not __debug__ or not binary.is_file():
        raise SystemExit("Build public_release first. Run Python without -O.")
    node = docker("run", "--pull=never", "--rm", "-d", "-p", "127.0.0.1::4200", image)
    try:
        base = "http://" + docker("port", node, "4200/tcp")
        assert base.startswith("http://127.0.0.1:")
        for _ in range(60):
            if subprocess.run(["docker", "exec", node, "/app/bin/kitsunebi", "pid"],
                              capture_output=True, timeout=15).returncode == 0:
                break
            time.sleep(.5)
        digest = docker("exec", node, "/app/bin/kitsunebi", "rpc", FIXTURE).splitlines()[-1]
        assert re.fullmatch("[a-f0-9]{64}", digest)
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)

            def download(name, old="-", url=base, mirrors=(), root=digest, success=True):
                result = subprocess.run([binary, url, root, "4195035", name, old, *mirrors],
                                        cwd=work, capture_output=True, text=True, timeout=120)
                if not success:
                    assert result.returncode != 0
                    return
                result.check_returncode()
                report = json.loads(result.stdout)
                print(name, report, flush=True)
                assert report["local_bytes"] + report["http_bytes"] == 4195035
                return report

            full = download("full")
            target = (folder/"full").read_bytes()
            assert len(target) == 4195035
            old = target[:1048576] + bytes(65536) + target[1114112:]
            (folder/"old").write_bytes(old)
            local = download("mixed", "old")
            assert 0 < local["local_bytes"] < len(target)
            assert local["response_bytes"] < full["response_bytes"]
            (folder/"bad").write_bytes(bytes(len(target)))
            assert download("damaged", "bad")["local_bytes"] == 0
            download("mirror", url="http://127.0.0.1:1", mirrors=[base])
            for name in ("mixed", "damaged", "mirror"):
                assert (folder/name).read_bytes() == target
            download("old", success=False)
            assert (folder/"old").read_bytes() == old
            download("wrong", "old", root="0"*64, success=False)
            assert not (folder/"wrong").exists()
            with http.server.HTTPServer(("127.0.0.1", 0), Relay) as relay:
                relay.origin = base.removeprefix("http://")
                relay.damage = False
                url = f"http://127.0.0.1:{relay.server_port}"
                threading.Thread(target=relay.serve_forever, daemon=True).start()
                try:
                    for name, old_file in (("slow-full", "-"), ("slow-mixed", "old")):
                        relay.transferred = 0
                        stats = download(name, old_file, url)
                        if old_file != "-":
                            assert stats["local_bytes"] > 0
                        assert (folder/name).read_bytes() == target
                        assert stats["response_bytes"] == relay.transferred
                    relay.damage = True
                    download("invalid-proof", url=url, success=False)
                    assert not (folder/"invalid-proof").exists()
                finally:
                    relay.shutdown()
    finally:
        docker("stop", node)


if __name__ == "__main__":
    run(sys.argv[1], Path(sys.argv[2]).resolve())
