# SPDX-License-Identifier: AGPL-3.0-or-later
"""Run against an already built source image with an empty disposable store."""
import http.server
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

from run import HERE, LOCAL, Relay, check_tauri, write_fixture


def docker(*args):
    return subprocess.check_output(["docker", *args], text=True).strip()


def main(image):
    docker("image", "inspect", "--format", "{{.Id}}", image)
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("KITSULAN_", "KITSUNEBI_")) or k == "KITSULAN_PG_PORT"}
    with tempfile.TemporaryDirectory() as work, http.server.HTTPServer((LOCAL, 0), Relay) as srv:
        folder = Path(work)
        write_fixture(folder)
        env.update(MIX_ENV="test", PILOT_DIR=work)
        core = subprocess.Popen(["mix", "run", str(HERE/"publish.exs")],
                                cwd=HERE.parents[2]/"services/core", env=env)
        node = None
        try:
            deadline = time.monotonic() + 180
            while not (folder/"issuer").exists():
                if core.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("Core did not start")
                time.sleep(.1)
            issuer = (folder/"issuer").read_text()
            node = docker("run", "--rm", "-d", "--pull=never", "-p", f"{LOCAL}::4200",
                          "-e", "KITSUNEBI_TRUSTED_ISSUERS="+issuer,
                          "-e", "KITSUNEBI_ADMIN_ISSUERS="+issuer, image)
            addr = docker("port", node, "4200/tcp")
            assert addr.startswith(LOCAL+":")
            srv.port = int(addr.split(":")[1])
            (folder/"ready").write_text(str(srv.port))
            (folder/"ready").rename(folder/"port")
            if core.wait(timeout=140) != 0:
                raise RuntimeError("Release publication failed")
            threading.Thread(target=srv.serve_forever, daemon=True).start()
            try:
                check_tauri(srv, env)
            finally:
                srv.shutdown()
        finally:
            if core.poll() is None:
                core.terminate()
                core.wait()
            if node:
                docker("stop", node)


if __name__ == "__main__":
    main(sys.argv[1])
