"""Локальная проверка. Внешние запросы не нужны, используются фиктивные данные."""
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import shutil
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs

from agent import Agent
import http.client
import notify
import probe

TG = {"token": "123:TEST_ONLY", "chat_id": "-42", "via": "direct"}


def event(state="firing"):
    return {"alerts": [{"labels": {"alertname": "KitsuDisk", "user": "private", "instance": "10.0.0.1",
                                   "severity": "EXTRA"}, "annotations": {"message": "raw log"},
                        "status": state, "startsAt": "2026-12-16T08:01:12Z", "endsAt": "2026-12-16T09:00:00Z"}]}


class MonitorTest(unittest.TestCase):
    def test_only_allowed_fields(self):
        alert = event()
        alert["alerts"] += event()["alerts"]
        self.assertEqual(notify.message("alpha", alert),
                         "alpha · critical · Проблема\nПроблема диска ядра\n2026-12-16 08:01:12 UTC")
        self.assertIn("Восстановлено", notify.message("alpha", event("resolved")))
        alert["alerts"][0]["labels"]["alertname"] = "untrusted"
        with self.assertRaises((ValueError, KeyError)):
            notify.message("alpha", alert)

    def test_no_implicit_direct(self):
        for via in ("", "auto", "socks5", "http"):
            with self.assertRaises((ValueError, KeyError)):
                notify.validate(dict(alias="alpha", mode="local", telegram=dict(TG, via=via)))
        with self.assertRaises(ValueError):
            notify.validate(dict(alias="10.0.0.1", mode="local"))

    def test_only_numbers_from_ready(self):
        now = int(time.time())
        stamp = datetime.fromtimestamp(now, timezone.utc).isoformat()
        health = {"disk": dict(status="low", checked_at=stamp, path="SECRET"),
                  "files": dict(status="ok", checked_at=stamp),
                  "clock": dict(status="off"),
                  "backup": dict(status="ok", checked_at=stamp, interval_hours=24,
                                 last_backup_at="2000-01-01T00:00:00Z")}
        data = dict(status="not_ready", database="ok", files="ok", voice="unavailable", health=health)
        m = probe.local_metrics(data, now, True)
        self.assertEqual(m, dict(core_up=1, database_up=1, files_up=1, voice_up=0,
                                 disk_problem=1, files_problem=0, backup_problem=1))
        health["backup"] = dict(status="off")
        self.assertEqual(probe.local_metrics(data, now, False)["backup_problem"], 0)
        self.assertEqual(probe.local_metrics(data, now, True)["backup_problem"], 1)

    def test_disabled_services(self):
        metrics = probe.local_metrics(dict(status="ready", database="ok", voice="off", files="off",
                                           health={"files": {"status": "off"}}), time.time(), False)
        for key in ("voice_up", "files_up", "files_problem"):
            self.assertNotIn(key, metrics)

    def test_webhook_retry_and_optional_telegram(self):
        config = dict(mode="local", alias="alpha")
        with Agent(("127.0.0.1", 0), config) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            def post(payload):
                conn = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=2)
                try:
                    conn.request("POST", "/alerts", json.dumps(payload))
                    with conn.getresponse() as response:
                        return response.status
                finally:
                    conn.close()
            try:
                with patch.object(notify, "send", side_effect=[False, True]) as send:
                    self.assertEqual(post(event()), 204)
                    send.assert_not_called()
                    config["telegram"] = TG
                    self.assertEqual(post({"alerts": []}), 400)
                    self.assertEqual(post(event()), 503)
                    self.assertEqual(post(event()), 204)
                    self.assertEqual(server.failures, 1)
                    self.assertEqual(send.call_count, 2)
            finally:
                server.shutdown()

    def test_secrets_not_in_process_arguments(self):
        with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0, '{"ok":true}')) as run:
            self.assertTrue(notify.send(TG, "text"))
            self.assertNotIn(TG["token"], str(run.call_args.args))
            self.assertEqual(run.call_args.kwargs["env"], {})


class FakeApi(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        self.server.requests.append(parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode()))
        self.send_response(200)
        self.send_header("Content-Length", "11")
        self.end_headers()
        self.wfile.write(b'{"ok":true}')


@unittest.skipUnless(all(shutil.which(x) for x in ("curl", "openssl", "xray")), "Нужны curl, openssl и xray")
class XrayTest(unittest.TestCase):
    def test_loopback(self):
        with tempfile.TemporaryDirectory() as folder:
            pem = Path(folder) / "test.pem"
            key = Path(folder) / "test.key"
            subprocess.run(["openssl", "req", "-newkey", "rsa:2048", "-nodes", "-x509", "-days", "1",
                            "-subj", "/CN=api.telegram.org", "-addext", "subjectAltName=DNS:api.telegram.org",
                            "-keyout", key, "-out", pem], check=True, stderr=subprocess.DEVNULL)
            with HTTPServer(("127.0.0.1", 0), FakeApi) as api:
                tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                tls.load_cert_chain(pem, key)
                api.socket = tls.wrap_socket(api.socket, server_side=True)
                api.requests = []
                threading.Thread(target=api.serve_forever, daemon=True).start()
                try:
                    self.check_routes(folder, api, pem)
                finally:
                    api.shutdown()

    def check_routes(self, folder, api, pem):
        run = subprocess.run
        def loopback(args, **kwargs):
            self.assertEqual(args[0], "curl")
            return run(args + ["--connect-to", f"api.telegram.org:443:127.0.0.1:{api.server_port}",
                               "--cacert", str(pem)], **kwargs)

        with patch.object(subprocess, "run", loopback):
            self.assertTrue(notify.send(TG, "alpha"))
            for via in ("http", "socks5"):
                with socket.socket() as sock:
                    sock.bind(("127.0.0.1", 0))
                    port = sock.getsockname()[1]
                proxy = dict(user="monitor", password="random-test", port=port)
                tg = dict(TG, via=via, proxy=proxy)
                settings = dict(accounts=[dict(user=proxy["user"], **{"pass": proxy["password"]})])
                if via == "socks5":
                    settings["auth"] = "password"
                inbound = dict(listen="127.0.0.1", port=port, protocol="socks" if via == "socks5" else "http",
                               settings=settings)
                config = Path(folder) / "xray.json"
                # Даже если тестовый клиент изменится, Xray может соединиться только с имитатором.
                config.write_text(json.dumps(dict(inbounds=[inbound], outbounds=[
                    dict(protocol="freedom", settings=dict(redirect=f"127.0.0.1:{api.server_port}"))])))
                process = subprocess.Popen(["xray", "run", "-c", str(config)],
                                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                try:
                    for _ in range(60):
                        if notify.proxy_up(tg):
                            break
                        time.sleep(.05)
                    self.assertTrue(notify.send(tg, "alpha"), via)
                    self.assertFalse(notify.send(dict(tg, proxy=dict(proxy, password="wrong")), "alpha"))
                finally:
                    process.terminate()
                    process.wait(timeout=5)
                self.assertFalse(notify.send(tg, "alpha"))
        self.assertEqual(api.requests, [{"chat_id": ["-42"], "text": ["alpha"]}] * 3)


if __name__ == "__main__":
    unittest.main()
