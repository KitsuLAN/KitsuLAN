"""Доставка в Telegram. Значения из аннотаций, меток и журналов не пересылаются."""
from datetime import datetime, timezone
import json
import re
import socket
import subprocess

PROBLEMS = {
    "KitsuProbeDown": ("critical", "Нет данных мониторинга"),
    "KitsuCoreDown": ("critical", "Ядро недоступно"),
    "KitsuDatabaseDown": ("critical", "Ошибка записи в БД"),
    "KitsuFilesDown": ("critical", "Kitsunebi недоступен"),
    "KitsuVoiceDown": ("critical", "LiveKit недоступен"),
    "KitsuDisk": ("critical", "Проблема диска ядра"),
    "KitsuStorage": ("warning", "Проблема хранилища файлов"),
    "KitsuClock": ("warning", "Проблема синхронизации часов"),
    "KitsuBackup": ("critical", "Сбой или просрочка резервной копии"),
    "KitsuRestarts": ("warning", "Частые перезапуски ядра"),
    "KitsuSiteDown": ("critical", "Сайт недоступен снаружи"),
    "KitsuTurnDown": ("critical", "TURN/TLS недоступен снаружи"),
    "KitsuSiteTLS": ("warning", "Истекает сертификат сайта"),
    "KitsuTurnTLS": ("warning", "Истекает сертификат TURN"),
    "KitsuProxyDown": ("critical", "Локальный прокси недоступен"),
    "KitsuDelivery": ("critical", "Ошибка доставки оповещений"),
}


def validate(config):
    if config["mode"] not in ("external", "local"):
        raise ValueError()
    port = config.get("core_port", 4000)
    if type(port) is not int or not 1 <= port <= 65535:
        raise ValueError()
    if config["mode"] == "external":
        for name in (config["site"], config.get("turn", "unused")):
            if not re.fullmatch(r"[a-zA-Z0-9.-]+", name):
                raise ValueError()
    if type(config.get("require_backup", False)) is not bool:
        raise ValueError()
    if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_-]{0,31}", config["alias"]):
        raise ValueError()
    if "telegram" not in config:
        return
    tg = config["telegram"]
    if not re.fullmatch(r"[0-9]+:[A-Za-z0-9_-]+", tg["token"]) or not re.fullmatch(r"-?[0-9]+", tg["chat_id"]):
        raise ValueError()
    if tg["via"] == "direct":
        if "proxy" in tg:
            raise ValueError()
        return
    if tg["via"] not in ("http", "socks5"):
        raise ValueError()
    proxy = tg["proxy"]
    if type(proxy["port"]) is not int or not 1 <= proxy["port"] <= 65535:
        raise ValueError()
    for key in ("user", "password"):
        if not re.fullmatch(r"[A-Za-z0-9_=-]{1,128}", proxy[key]):
            raise ValueError()


def message(alias, payload):
    # Один узел на отправителя. Alertmanager группирует по alertname.
    alerts = payload["alerts"]
    names = {a["labels"]["alertname"] for a in alerts}
    if len(names) != 1 or payload.get("truncatedAlerts"):
        raise ValueError()
    severity, problem = PROBLEMS[names.pop()]
    statuses = {a["status"] for a in alerts}
    if not statuses <= {"firing", "resolved"}:
        raise ValueError()
    firing = "firing" in statuses
    state = "Проблема" if firing else "Восстановлено · прежняя проблема"
    key = "startsAt" if firing else "endsAt"
    times = [datetime.fromisoformat(a[key].replace("Z", "+00:00")).astimezone(timezone.utc)
             for a in alerts if not firing or a["status"] == "firing"]
    stamp = min(times) if firing else max(times)
    return f"{alias} · {severity} · {state}\n{problem}\n{stamp:%Y-%m-%d %H:%M:%S} UTC"


def proxy_up(tg):
    try:
        with socket.create_connection(("127.0.0.1", tg["proxy"]["port"]), timeout=2):
            return 1
    except OSError:
        return 0


def send(tg, text):
    # Секреты передаются curl через stdin. Не наследуем .curlrc и переменные
    # прокси, не следуем редиректам. У каждого режима ровно один маршрут.
    args = ["curl", "-q", "--silent", "--fail", "--max-time", "10",
            "--connect-timeout", "5", "--proto", "=https", "--config", "-"]
    options = ['url = "https://api.telegram.org/bot' + tg["token"] + '/sendMessage"']
    if tg["via"] == "direct":
        args += ["--proxy", ""]
    else:
        proxy = tg["proxy"]
        scheme = {"http": "http", "socks5": "socks5h"}[tg["via"]]
        args += ["--proxy", f"{scheme}://127.0.0.1:{proxy['port']}", "--noproxy", ""]
        options.append(f'proxy-user = "{proxy["user"]}:{proxy["password"]}"')
    options.extend(['data-urlencode = "chat_id=' + tg["chat_id"] + '"',
                    'data-urlencode = ' + json.dumps("text=" + text, ensure_ascii=False)])
    try:
        proc = subprocess.run(args, input="\n".join(options) + "\n", text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              env={}, timeout=12, check=True)
        return json.loads(proc.stdout).get("ok") is True
    except (OSError, ValueError, AttributeError, subprocess.SubprocessError):
        return False
