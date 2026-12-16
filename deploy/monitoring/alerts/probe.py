"""А7. Преобразуем только известные поля /readyz и результаты HTTPS в числа."""
import http.client
import json
import ssl
import time
from datetime import datetime


def timestamp(value):
    try:
        date = datetime.fromisoformat(value.replace("Z", "+00:00"))
        return date.timestamp() if date.tzinfo else 0
    except (AttributeError, ValueError, OverflowError, OSError):
        return 0


def local_metrics(data, now, require_backup):
    metrics = {"core_up": int(data.get("status") in ("ready", "not_ready"))}
    if not metrics["core_up"]:
        return metrics
    start = data.get("started_at")
    if type(start) is int and start > 0:
        metrics["started_seconds"] = start
    for name in ("database", "files", "voice"):
        if name != "database" and data.get(name) == "off":
            continue
        metrics[name + "_up"] = int(data.get(name) == "ok")

    health = data.get("health", {})
    for name in ("clock", "disk", "files", "backup"):
        report = health.get(name, {})
        status = report.get("status")
        if status == "off" and name in ("clock", "backup", "files"):
            if name == "backup":
                metrics["backup_problem"] = int(require_backup)
            continue
        age = now - timestamp(report.get("checked_at"))
        current = -60 <= age < (7200 if name == "clock" else 1200)
        if name == "backup":
            interval = report.get("interval_hours")
            last = timestamp(report.get("last_backup_at"))
            fresh = type(interval) is int and interval > 0 and -60 <= now - last < interval * 7200
            metrics["backup_problem"] = int(status != "ok" or not current or not fresh)
        else:
            metrics[name + "_problem"] = int(status != "ok" or not current)
    return metrics


def read_json(conn, path, statuses):
    conn.request("GET", path, headers={"Connection": "close"})
    response = conn.getresponse()
    if response.status not in statuses:
        raise ValueError()
    return json.loads(response.read(65536))


def local(config):
    conn = http.client.HTTPConnection("127.0.0.1", config.get("core_port", 4000), timeout=6)
    try:
        return local_metrics(read_json(conn, "/readyz", (200, 503)), time.time(),
                             config.get("require_backup", False))
    except (OSError, http.client.HTTPException, ValueError, AttributeError, TypeError):
        return {"core_up": 0}
    finally:
        conn.close()


def external(host, kind, port=443):
    metrics = {kind + "_up": 0}
    conn = http.client.HTTPSConnection(host, port, timeout=5)
    try:
        conn.connect()
        metrics[kind + "_expires_seconds"] = int(ssl.cert_time_to_seconds(conn.sock.getpeercert()["notAfter"]))
        if kind == "site":
            body = read_json(conn, "/health", (200,))
            if body.get("status") != "ok":
                return metrics
        metrics[kind + "_up"] = 1
    except (OSError, http.client.HTTPException, ValueError, AttributeError, KeyError):
        pass
    finally:
        conn.close()
    return metrics


def collect(config):
    if config["mode"] == "local":
        return local(config)
    metrics = external(config["site"], "site")
    if config.get("turn"):
        metrics.update(external(config["turn"], "turn"))
    return metrics
