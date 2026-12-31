"""А4. Настройка Restic и восстановление одиночной установки на чистой машине."""
import argparse
from datetime import datetime, timezone
import fcntl
import json
import os
import re
import subprocess as sp
import sys
import time

from release import (ROOT, ENV, STORE, PENDING, REQUIRED, containers, core_check,
                     docker, ids, require, run, start_services, wait_for, web_check)


def compose(*args, **kwargs):
    return docker("compose", "-f", "deploy/compose.yaml", "--profile", "backup", *args, **kwargs)


def backup(*command, capture=False, revision=None):
    options = ["-e", "RECOVERY_REVISION=" + revision] if revision else []
    return compose("run", "--rm", "--no-deps", *options, "backup", *command, capture=capture)


def select_snapshot(rows, wanted):
    matches = [r for r in rows if r.get("hostname") == "kitsulan" and "kitsulan" in (r.get("tags") or [])
               and (wanted == "latest" or r["id"].startswith(wanted))]
    require(matches, "Снимок KitsuLAN не найден")
    require(wanted == "latest" or len(matches) == 1, "Неоднозначный ID снимка")
    return max(matches, key=lambda row: snapshot_time(row))


def snapshot_time(row):
    return datetime.fromisoformat(row["time"].replace("Z", "+00:00")).timestamp()


def validate(config, revision):
    settings = config["services"]["backup"]["environment"]
    require(settings.get("RESTIC_REPOSITORY", "").startswith(("rest:", "s3:", "rclone:", "sftp:", "b2:", "azure:", "gs:")),
            "Задайте выделенный внешний RESTIC_REPOSITORY в deploy/.env")
    require(settings.get("RESTIC_PASSWORD"), "В deploy/.env нужен сохранённый RESTIC_PASSWORD")
    require(settings["BACKUP_CLIENT_DIR"] == "./web/" + revision,
            "Нужна ревизия Git из сохранённого KITSULAN_CLIENT_DIR")
    require(1 <= int(settings["BACKUP_INTERVAL_HOURS"]) <= 24, "Интервал должен быть от 1 до 24 ч")
    require(0 <= int(settings["BACKUP_FIRST_DELAY_MINUTES"]) < 1440, "Проверьте задержку первого снимка")


def ensure_empty(config):
    project = config["name"]
    require(not containers(project), "В проекте уже есть контейнеры. Нужна чистая установка")
    existing = set(docker("volume", "ls", "-q", capture=True).splitlines())
    for volume in config["volumes"].values():
        require(not volume.get("external") and volume["name"] not in existing,
                "Том уже существует или подключён извне: " + volume["name"])


def enable(config, revision):
    current = ids(containers(config["name"]))
    require(REQUIRED <= current.keys() and core_check(current["core"], revision),
            "Сначала проверьте готовность исходной установки")
    compose("build", "backup")
    backup("backup.sh", "--quick")
    backup("restic", "check")
    compose("up", "-d", "--no-deps", "--no-build", "backup")
    print("Расписание включено. Проверьте снимок на другой машине.")


def verify_swarm(core):
    result = docker("exec", core, "kitsulan", "rpc",
                    'IO.puts("SWARM_OK #{Kitsulan.Files.Swarm.restore!()}")',
                    capture=True, timeout=1800)
    require(re.fullmatch(r"SWARM_OK [0-9]+", result.strip().split("\n")[-1]),
            "Сверка пропусков не подтверждена. Оставьте внешний доступ закрытым.")
    print("Сверены поколения и пропуска", result.strip().split()[-1], flush=True)


def restore(config, revision, wanted, *, edge_host_ca=False):
    started = time.monotonic()
    require(wanted == "latest" or re.fullmatch(r"[a-f0-9]{8,64}", wanted), "Нужен ID снимка или latest")
    ensure_empty(config)
    run("deploy/build.sh", env=dict(os.environ, COMPOSE_PROFILES="backup"))
    run("deploy/web.sh")
    ensure_empty(config)
    overlays = ("-f", "deploy/compose.host-ca.yaml") if edge_host_ca else ()
    compose(*overlays, "create", "--no-build", *sorted(REQUIRED))
    target = ids(containers(config["name"]))
    require(target.keys() == REQUIRED, "Неожиданный состав установки")
    rows = json.loads(backup("restic", "snapshots", "--json", "--host", "kitsulan",
                             "--tag", "kitsulan", capture=True))
    row = select_snapshot(rows, wanted)
    snapshot = row["id"]
    saved = backup("restic", "dump", snapshot, "/work/revision", capture=True)
    require(saved == revision, "Снимок другой версии. Требуется " + saved[:40])
    dump_start = int(backup("restic", "dump", snapshot, "/work/started", capture=True))
    print("Снимок", snapshot, "от", row["time"], flush=True)
    backup("restic", "check")
    compose("up", "-d", "--no-build", "--wait", "postgres")
    backup("restore.sh", snapshot, "--yes", revision=revision)
    start_services(target)
    wait_for(lambda: core_check(target["core"], revision), "ядро, Gateway, файлы и голос")
    verify_swarm(target["core"])
    docker("start", target["edge"], capture=True)
    wait_for(lambda: web_check(target, False), "веб-клиент")
    print("Восстановление завершено", datetime.now(timezone.utc).isoformat())
    print("Возраст снимка при завершении, с", int(time.time() - snapshot_time(row)))
    print("Время с начала дампа базы, с", int(time.time()) - dump_start)
    print("Длительность со сборкой, с", round(time.monotonic() - started))
    print("Расписание выключено. До открытия проверьте MFA, роли, сообщения и файлы.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("enable")
    restore_parser = commands.add_parser("restore")
    restore_parser.add_argument("--snapshot", default="latest")
    restore_parser.add_argument("--edge-host-ca", action="store_true",
                                help="подключить системные сертификаты Debian к Angie для внутреннего ACME")
    restore_parser.add_argument("--isolated", action="store_true", required=True,
                                help="подтверждаю изоляцию VM от пользователей и внешних интеграций")
    args = parser.parse_args()
    os.chdir(ROOT)
    require(ENV.is_file() and ENV.stat().st_mode & 0o077 == 0, "Нужен deploy/.env с правами 0600")
    require(not any(k.startswith(("COMPOSE_", "RESTIC_", "KITSULAN_", "KITSUNEBI_", "BACKUP_"))
                    for k in os.environ), "Настройки берутся только из deploy/.env. Уберите переопределения")
    STORE.mkdir(exist_ok=True, mode=0o700)
    with (STORE / "release.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        require(not PENDING.exists(), "Сначала завершите обновление А3")
        run("deploy/check-alpha.sh")
        config = json.loads(compose("config", "--format", "json", capture=True))
        revision = run("git", "rev-parse", "HEAD", capture=True)
        validate(config, revision)
        if args.action == "enable":
            enable(config, revision)
        else:
            restore(config, revision, args.snapshot, edge_host_ca=args.edge_host_ca)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, sp.SubprocessError, ValueError, KeyError) as error:
        print("А4:", error, file=sys.stderr)
        sys.exit(1)
