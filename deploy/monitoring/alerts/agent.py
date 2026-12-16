"""А7. Метрики и локальный webhook для Alertmanager."""
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import sys
import threading

import notify
import probe


class Agent(ThreadingHTTPServer):
    def __init__(self, address, config):
        notify.validate(config)
        self.config = config
        self.failures = 0
        self.lock = threading.Lock()
        super().__init__(address, Handler)

    def handle_error(self, request, client_address):
        # Исключения могут содержать конфигурацию, URL либо тело оповещения.
        print("Ошибка обработки запроса А7", file=sys.stderr)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != "/metrics":
            return self.send_error(404)
        config = self.server.config
        metrics = probe.collect(config)
        tg = config.get("telegram")
        if tg:
            metrics["delivery_failures_total"] = self.server.failures
            if tg["via"] != "direct":
                metrics["proxy_up"] = notify.proxy_up(tg)
        body = "".join(f"kitsulan_watch_{k} {v}\n" for k, v in metrics.items()).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.path != "/alerts":
            return self.send_error(404)
        config = self.server.config
        try:
            self.connection.settimeout(5)
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 262144:
                raise ValueError()
            text = notify.message(config["alias"], json.loads(self.rfile.read(size)))
        except (ValueError, KeyError, TypeError, AttributeError, OverflowError, RecursionError):
            return self.send_error(400)
        status = 204
        if "telegram" in config:
            with self.server.lock:
                if not notify.send(config["telegram"], text):
                    self.server.failures += 1
                    status = 503  # повторяет Alertmanager
        self.send_response(status)
        self.end_headers()


if __name__ == "__main__":
    try:
        with open(sys.argv[1], encoding="utf-8") as handle:
            server = Agent(("127.0.0.1", 19095), json.load(handle))
    except (OSError, ValueError, KeyError, TypeError, IndexError):
        sys.exit("А7 — проверьте файл настроек, права чтения и доступность порта 19095")
    server.serve_forever()
