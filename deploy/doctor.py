"""Локальная диагностика одиночной установки А1. Не печатаем сырой вывод команд."""
import argparse
from datetime import datetime
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import time

import versions
from release import ROOT, ENV, PENDING, REQUIRED

COMPOSE = ("docker", "compose", "-f", "deploy/compose.yaml", "--profile", "backup")
GIB = 1024 ** 3
LABELS = {
    "config": "Настройки", "maintenance": "Обновление", "host_disk": "Диск установки",
    "docker": "Docker", "services": "Контейнеры", "revision": "Версия ядра",
    "ready": "Готовность", "database": "Запись в PostgreSQL", "files": "Kitsunebi",
    "voice": "LiveKit", "file_revision": "Версия Kitsunebi", "storage": "Хранилище файлов", "disk": "Диск ядра",
    "clock": "Часы", "schedule": "Расписание Restic", "backup": "Копия Restic",
    "dns": "DNS сайта", "turn_dns": "DNS TURN", "tls": "TLS встроенного Angie",
    "client": "Веб-клиент", "public": "Доступ из интернета",
}


def command(*args, timeout=12):
    # Даже stderr Compose может содержать значения переменных и URL с паролями.
    try:
        result = subprocess.run(args, cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True,
                                timeout=timeout, check=True, text=True)
        return result.stdout.strip()
    except (OSError, UnicodeError, subprocess.SubprocessError):
        return None


def obj(text):
    try:
        value = json.loads(text or "{}")
        return value if isinstance(value, dict) else {}
    except (ValueError, RecursionError):
        return {}


def age(timestamp):
    if not isinstance(timestamp, str):
        return None
    try:
        stamp = datetime.fromisoformat(timestamp.replace("Z", "+00:00"))
        if stamp.tzinfo is not None:
            return time.time() - stamp.timestamp()
    except (ValueError, OSError, OverflowError):
        pass
    return None


def backup_status(report):
    status = report.get("status")
    if status == "off":
        return "skip", "Нет локальных меток резервирования"
    seconds = age(report.get("last_backup_at"))
    interval = report.get("interval_hours")
    checked = age(report.get("checked_at"))
    if checked is not None and not -60 <= checked <= 1200:
        return "error", "Устарели результаты проверки Restic. Проверьте состояние ядра"
    if status == "failed":
        return "error", "Сбой копирования или проверки. Проверьте журнал backup"
    if status == "stale" or (seconds is not None and type(interval) is int and seconds >= 7200 * interval):
        return "error", "Успешной копии нет два интервала. Проверьте расписание"
    if status == "unknown" and not report.get("checked_at"):
        return "skip", "Ядро ещё не проверило метки Restic"
    if status != "ok" or seconds is None or seconds < -60 or type(interval) is not int or interval <= 0:
        return "error", "Нет достоверной даты успешной копии. Проверьте backup и часы"
    return "ok", f"Последний успех {max(0, int(seconds // 60))} мин назад, интервал {interval} ч"


def health_status(key, report):
    status = report.get("status")
    if key == "backup":
        return backup_status(report)
    if status == "off":
        return "skip", "Проверка отключена"
    if status == "unknown" and not report.get("checked_at"):
        return "skip", "Нет первого замера. Повторите через 15 секунд"
    elapsed = age(report.get("checked_at"))
    if elapsed is None or elapsed < -60 or elapsed > (7200 if key == "clock" else 1200):
        return "error", "Нет актуального замера. Проверьте часы и состояние ядра"
    if key == "clock":
        offset = report.get("offset_ms")
        if type(offset) not in (int, float):
            return "error", "Нет ответа от источников времени. Проверьте SNTP"
        if status != "ok" or not abs(offset) <= 1000:
            return "error", "Смещение часов. Проверьте синхронизацию времени на VM"
        return "ok", f"Смещение {offset:.0f} мс"
    if status == "low":
        return "error", "Мало места. Проверьте свободное место и лимит хранилища"
    if status != "ok":
        return "error", "Проверьте состояние диска и хранилища в админке"
    free = report.get("free_bytes" if key == "disk" else "disk_free_bytes")
    return "ok", f"Свободно {free / GIB:.1f} ГиБ" if type(free) is int else "Проверено ядром"


def dns(host):
    if not host:
        return "skip", "Имя не задано"
    try:
        ipaddress.ip_address(host)
        return "skip", "Задан IP"
    except ValueError:
        pass
    # Ограничиваем время системного резолвера даже при недоступном DNS.
    result = command(sys.executable, "-c", "import socket,sys;socket.getaddrinfo(sys.argv[1],443)",
                     host, timeout=6)
    if result is None:
        return "error", "Имя не разрешается с этой машины. Проверьте DNS"
    return "ok", "Имя разрешается локально"


def execute(service, *args):
    return command(*COMPOSE, "exec", "-T", service, *args)


def tls_status(host):
    try:
        ipaddress.ip_address(host)
        verify = "-verify_ip"
    except ValueError:
        verify = "-verify_hostname"
    # Проверяем именно выдаваемый сертификат. Для self и split доверяем
    # только локальному сертификату, для ACME используем доверенные CA.
    result = execute("edge", "sh", "-ec", """
        test "$KITSULAN_HOST" = "$1"
        set -- -connect 127.0.0.1:443 -servername "$1" "$2" "$1" -verify_return_error
        if grep -q 'ssl_certificate /var/lib/angie/self/cert.pem' /etc/angie/angie.conf; then
            set -- "$@" -CAfile /var/lib/angie/self/cert.pem
        fi
        cert=$(openssl s_client "$@" </dev/null)
        printf '%s' "$cert" | openssl x509 -checkend 0 >/dev/null
        if printf '%s' "$cert" | openssl x509 -checkend 604800 >/dev/null; then
            echo valid
        else
            echo expiring
        fi
    """, "doctor", host, verify)
    if result == "valid":
        return "ok", "Имя и срок действия проверены"
    if result == "expiring":
        return "warn", "До истечения менее недели. Проверьте продление"
    return "error", "Проверьте имя, цепочку, срок сертификата и журнал edge"


def client_status(commit, ready):
    def fetch(path):
        return execute("core", "sh", "-ec", """
            curl -kfs --max-time 7 --connect-to "$PHX_HOST:443:edge:443" "https://$PHX_HOST$1"
        """, "doctor", path)

    web = obj(fetch("/kitsulan-build.json"))
    build = web.get("build")
    if ready.get("build_number") and (web.get("version") != ready.get("version")
                                      or web.get("build_number") != ready["build_number"]
                                      or web.get("core_version") != versions.LIB["version"]):
        return "error", "Версии клиента, ядра и kitsunebi-core не согласованы"
    if not build or not commit or build != commit:
        return "error", "Не получена сборка ядра через Angie. Проверьте каталог клиента и обслуживание"
    asset = re.search(r'/assets/[a-zA-Z0-9._/-]+\.js', fetch("/") or "")
    if not asset or ".." in asset[0] or execute("core", "sh", "-ec", """
        curl -kfs --max-time 7 --connect-to "$PHX_HOST:443:edge:443" -o /dev/null \
          -w '%{http_code}' "https://$PHX_HOST$1"
    """, "doctor", asset[0]) != "200":
        return "error", "Проверьте index.html и ресурсы веб-клиента"
    return "ok", "Страница доступна, сборка совпадает с ядром"


def revision_status(commit, client_dir, ready):
    match = re.fullmatch(r"\./web/([0-9a-f]{40})", client_dir)
    if not match or commit != match[1][:12]:
        return "error", "Ядро не соответствует KITSULAN_CLIENT_DIR. Проверьте обновление"
    if command("git", "rev-parse", "HEAD") != match[1]:
        return "warn", "Запущенная версия отличается от рабочей копии или Git недоступен"
    count = command("git", "rev-list", "--count", "HEAD")
    if not count or not count.isdecimal() or ready.get("version") != versions.VERSION or ready.get("build_number") != count:
        return "error", "Версия ядра или номер сборки расходятся с release.json и Git"
    return "ok", versions.display(versions.VERSION, count, commit)


def file_revision_status(service, report):
    context = service.get("build", {}).get("context", "")
    match = re.search(r"#([0-9a-f]{40})$", context)
    if not match or not report.get("node_commit"):
        return "skip", "Не получена ревизия узла или не закреплён SHA сборки"
    expected = match[1][:12]
    if report["node_commit"] != expected:
        return "error", "Сверьте сборку узла с ревизией в Compose"
    if match[1] == versions.NODE["revision"]:
        if not versions.node_matches(report):
            return "error", "Версии Kitsunebi и kitsunebi-core расходятся с release.json"
        label = versions.display(versions.NODE["version"], versions.NODE["build"], expected)
        core = versions.display(versions.LIB["version"], versions.LIB["build"], versions.LIB["revision"])
        return "ok", f"{label} · kitsunebi-core {core}"
    return "ok", f"Совпадает с Compose ({expected})"


def diagnose():
    results = {}

    def record(key, status, message):
        results[key] = (status, message)

    def test(key, passed, success, failure):
        record(key, "ok" if passed else "error", success if passed else failure)

    record("public", "skip", "Запустите deploy/homelab/check.py из другой сети")
    test("maintenance", not PENDING.exists(), "Нет незавершённого А3", "Проверьте deploy/rollback.sh --status")
    usage = shutil.disk_usage(ROOT)
    test("host_disk", usage.free >= max(GIB, usage.total / 10),
         f"Свободно {usage.free / GIB:.1f} ГиБ", "Свободно меньше 1 ГиБ или 10%")
    docker = command("docker", "info", "--format", "{{.ServerVersion}}")
    test("docker", docker, "Демон доступен", "Проверьте Docker и права доступа к демону")
    if not ENV.is_file():
        record("config", "error", "Нет deploy/.env. Для существующей установки восстановите его из копии")
        return results
    if any(os.getenv(k) for k in ("COMPOSE_FILE", "COMPOSE_ENV_FILES", "COMPOSE_PROJECT_NAME",
                                  "KITSULAN_CLIENT_DIR", "KITSUNEBI_SOURCE")):
        record("config", "error", "Уберите переопределения Compose. Нужна одиночная установка А1")
        return results
    config = obj(command(*COMPOSE, "config", "--format", "json"))
    services = config.get("services", {})
    if not REQUIRED <= services.keys() or "backup" not in services:
        record("config", "error", "Проверьте Compose v2 и синтаксис deploy/.env")
        return results
    if ENV.stat().st_mode & 0o077:
        record("config", "error", "Ограничьте права на deploy/.env до 0600")
    else:
        test("config", command("deploy/check-alpha.sh") is not None, "Проверка А1 пройдена",
             "Запустите deploy/check-alpha.sh локально и проверьте настройки")
    edge = services["edge"]["environment"]
    backup = services["backup"]["environment"]
    host = edge["KITSULAN_HOST"]
    record("dns", *dns(host))
    record("turn_dns", *dns(edge.get("KITSULAN_TURN_HOST")))
    if not docker:
        return results
    rows = command(*COMPOSE, "ps", "--all", "--format", "{{.Service}} {{.State}}")
    if rows is None:
        record("services", "error", "Не удалось получить состояние Compose")
        return results
    running = {name for name in REQUIRED | {"backup"} if name + " running" in rows.splitlines()}
    missing = sorted(REQUIRED - running)
    test("services", not missing, "Обязательные службы запущены", "Не запущены " + ", ".join(missing))
    if "backup" in running or backup.get("RESTIC_REPOSITORY"):
        test("schedule", "backup" in running and backup.get("RESTIC_REPOSITORY"),
             "Служба backup запущена", "Проверьте репозиторий и профиль backup")
    else:
        record("schedule", "skip", "Restic не настроен. См. deploy/RECOVERY.md")
    if "edge" in running:
        record("tls", *tls_status(host))
    if "core" not in running:
        return results
    # Не используем curl -f. При HTTP 503 ядро сообщает причину по каждой службе.
    ready = obj(execute("core", "curl", "-s", "--max-time", "10", "http://localhost:4000/readyz"))
    test("ready", ready.get("status") == "ready", "Ядро готово", "Проверьте /readyz и журнал core")
    if not ready:
        return results
    commit = ready.get("commit")
    record("revision", *revision_status(commit, backup.get("BACKUP_CLIENT_DIR", ""), ready))
    for key, service in (("database", "postgres"), ("files", "kitsunebi"), ("voice", "livekit")):
        if key != "database" and ready.get(key) == "off":
            record(key, "skip", "Отключено в ядре")
        else:
            test(key, ready.get(key) == "ok", "Доступно", "Проверьте службу " + service)
    health = ready.get("health")
    if not isinstance(health, dict):
        health = {}
    for key in ("disk", "clock", "storage", "backup"):
        report = health.get("files" if key == "storage" else key)
        if isinstance(report, dict):
            record(key, *health_status(key, report))
            if key == "storage":
                record("file_revision", *file_revision_status(services["kitsunebi"], report))
        elif key != "backup" or "backup" in running:
            record(key, "error", "Ядро не вернуло ожидаемую проверку")
    if "edge" in running:
        record("client", *client_status(commit, ready))
    return results


def render(results, as_json):
    checks = []
    for key, label in LABELS.items():
        status, message = results.get(key, ("skip", "Нет данных или недоступна зависимость"))
        checks.append(dict(id=key, label=label, status=status, message=message))
    counts = {s: sum(c["status"] == s for c in checks) for s in ("ok", "warn", "error", "skip")}
    if as_json:
        print(json.dumps(dict(checks=checks, counts=counts), ensure_ascii=False))
    else:
        names = {"ok": "ОК", "warn": "ВНИМАНИЕ", "error": "ОШИБКА", "skip": "ПРОПУСК"}
        for row in checks:
            print(f'{names[row["status"]]:<10} {row["label"]:<24} {row["message"]}')
        print(" · ".join(f"{names[k]} {v}" for k, v in counts.items()))
    return int(counts["error"] > 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true", help="отчёт для автоматизации")
    args = parser.parse_args()
    try:
        report = diagnose()
    except (OSError, KeyError, TypeError, AttributeError, ValueError, OverflowError):
        report = {"config": ("error", "Не удалось обработать параметры или ответ службы")}
    sys.exit(render(report, args.json))
