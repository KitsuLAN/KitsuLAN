"""Обновление одиночной установки А1 на отдельном наборе томов Docker."""
import argparse
import versions
import fcntl
import json
import os
from pathlib import Path
import re
import secrets
import subprocess as sp
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
DEPLOY = ROOT / "deploy"
ENV = DEPLOY / ".env"
STORE = DEPLOY / "pre-update"
PENDING = STORE / "pending.json"
LAST = STORE / "last.json"
REQUIRED = {"core", "postgres", "edge", "kitsunebi", "kitsunebi-peer", "livekit"}
HOST_CA = "/etc/ssl/certs/ca-certificates.crt"


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def run(*args, capture=False, env=None, timeout=None):
    result = sp.run(args, check=True, text=True, stdout=sp.PIPE if capture else None,
                    env=env, timeout=timeout)
    if capture:
        return result.stdout.strip()


def docker(*args, **kw):
    return run("docker", *args, **kw)


def atomic(path, content):
    tmp = path.with_suffix(".tmp-" + secrets.token_hex(5))
    with tmp.open("x") as handle:
        handle.write(content)
        handle.flush()
        os.fsync(handle.fileno())
    tmp.replace(path)
    sync_directory(path.parent)


def sync_directory(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def phase(state, name):
    state["phase"] = name
    atomic(PENDING, json.dumps(state))
    print("А3 —", name, flush=True)


def containers(project):
    ids = docker("ps", "-aq", "--no-trunc", "--filter",
                 "label=com.docker.compose.project=" + project, capture=True).split()
    if not ids:
        return {}
    result = {}
    for item in json.loads(docker("inspect", *ids, capture=True)):
        labels = item["Config"]["Labels"]
        service = labels["com.docker.compose.service"]
        require(service not in result and labels.get("com.docker.compose.oneoff", "").lower() != "true",
                "Нужен одиночный Compose без временных контейнеров")
        result[service] = item
    return result


def ids(items):
    return {name: item["Id"] for name, item in items.items()}


def setting(text, key, value):
    text = re.sub(rf"^{key}=.*\n?", "", text, flags=re.MULTILINE)
    return text.rstrip("\n") + f"\n{key}={value}\n"


def rpc(core, operation):
    script = (DEPLOY / "maintenance.exs").read_text()
    return docker("exec", core, "kitsulan", "rpc", "operation = " + operation + "\n" + script,
                  capture=True, timeout=30).splitlines()[-1]


def restore_notice(core, prepared):
    _, ident, original = prepared.split(":")
    require(rpc(core, '{:restore, ' + ident + ', "' + original + '"}') == "OK",
            "Не удалось восстановить объявление")


def warn(core, seconds, state):
    if not seconds:
        return
    prepared = rpc(core, ":prepare")
    require(re.fullmatch(r"\d+:\d+:[a-zA-Z0-9+/=]*", prepared), "Не удалось подготовить объявление")
    version, ident, _ = prepared.split(":")
    state["notice"] = prepared
    phase(state, "warning")
    deadline = int(time.time()) + seconds
    require(rpc(core, f"{{:warn, {version}, {ident}, {deadline}}}") == "OK",
            "Не удалось разослать предупреждение")
    print(f"Предупреждение отправлено. До обслуживания {seconds} с.", flush=True)
    time.sleep(max(0, deadline - time.time()))


def stop(items):
    # Сначала внешние соединения и фоновые копии, база последней.
    for group in (["edge", "backup"], ["livekit", "core", "prometheus"],
                  ["kitsunebi"], ["kitsunebi-peer"], ["postgres"]):
        selected = [items[key] for key in group if key in items]
        if selected:
            docker("stop", "-t", "10" if group == ["kitsunebi-peer"] else "60", *selected, capture=True)


def volumes(items):
    result = {}
    for service, item in items.items():
        for mount in item["Mounts"]:
            # У старого backup образ postgres:18 объявлял пустой анонимный
            # том. Настоящая база находится у отдельного сервиса postgres.
            if service == "backup" and mount["Destination"] == "/var/lib/postgresql":
                continue
            if mount["Type"] == "volume":
                result[mount["Name"]] = None
    for volume in json.loads(docker("volume", "inspect", *result, capture=True)):
        key = volume["Labels"]["com.docker.compose.volume"]
        require(volume["Driver"] == "local" and not volume["Options"], "Нужны локальные тома Docker")
        result[volume["Name"]] = key
    return {key: name for name, key in result.items()}


def edge_overlays(edge):
    """Сохранить существующий системный набор CA, не исполняя сторонний Compose-файл."""
    for mount in edge["Mounts"]:
        if mount["Destination"] == HOST_CA:
            require(mount["Type"] == "bind" and mount["Source"] == HOST_CA and mount["RW"] is False,
                    "Нестандартное подключение сертификатов Angie. Проверьте конфигурацию до обновления")
            return ("-f", "deploy/compose.host-ca.yaml")
    return ()


def volume_pairs(old, new):
    source, target = volumes(old), volumes(new)
    require(source.keys() == target.keys() and set(source.values()).isdisjoint(target.values()),
            "Набор томов изменился или тома пересекаются")
    require("edge" in source and "postgres" in source, "Отсутствуют обязательные тома")
    return {key: (source[key], target[key]) for key in source}


def copy_data(pairs, image):
    for key, (source, target) in pairs.items():
        print("Копирование тома", key, flush=True)
        docker("run", "--rm", "--network", "none", "--user", "0:0", "--entrypoint", "sh",
               "--mount", f"type=volume,source={source},target=/source,readonly",
               "--mount", f"type=volume,source={target},target=/target",
               image, "-ec", "cp -a /source/. /target/")


def closed_edge(new):
    # Проверить запрет записи ещё до запуска ядра с миграциями.
    return docker("run", "--rm", "--network", "container:" + new["edge"]["Id"],
                  "--entrypoint", "curl", new["core"]["Image"], "-ks", "--max-time", "5",
                  "-o", "/dev/null", "-w", "%{http_code}", "-X", "POST",
                  "https://localhost/rpc/", capture=True, timeout=15) == "503"


def wait_for(check, description, timeout=120):
    end = time.monotonic() + timeout
    while True:
        try:
            if check():
                return
        except (sp.SubprocessError, ValueError):
            pass
        if time.monotonic() >= end:
            raise RuntimeError("Не пройдена проверка: " + description)
        time.sleep(2)


def core_check(core, revision, candidate=False):
    def curl(*args):
        return docker("exec", core, "curl", "-fs", "--max-time", "5", *args, capture=True, timeout=10)
    data = json.loads(curl("http://localhost:4000/readyz"))
    if data["commit"] != revision[:12] or any(data.get(k) != "ok" for k in ("database", "files", "voice")):
        return False
    web = json.loads(docker("exec", core, "cat", "/client/kitsulan-build.json", capture=True))
    if web["build"] != revision[:12] or (candidate and not versions.compatible(data, web, versions.number())):
        return False
    curl("-o", "/dev/null", "-H", "Content-Type: application/proto", "--data-binary", "",
         "http://localhost:4000/rpc/kitsulan.instance.v1.InstanceService/GetInstanceInfo")
    # После 101 соединение остаётся открытым, curl завершается по тайм-ауту.
    status = docker("exec", core, "sh", "-c", """
        curl -s -o /dev/null -w '%{http_code}' --max-time 1 --http1.1 \
          -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
          -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' http://localhost:4000/gateway || test $? = 28
    """, capture=True, timeout=6)
    return status == "101"


def web_check(items, closed):
    expected = "503" if closed else "200"
    status = docker("exec", items["core"], "sh", "-c", """
        curl -ks --max-time 5 -o /dev/null -w '%{http_code}' --connect-to "$PHX_HOST:443:edge:443" "https://$PHX_HOST/"
    """, capture=True, timeout=10)
    if status != expected:
        return False
    docker("exec", items["edge"], "sh", "-ec",
           "cd /srv/client && test -s index.html && test -s sw.js && test -s kitsulan-build.json && ls assets/*.js >/dev/null",
           capture=True)
    return True


def restore(state):
    old = state["old"]
    require(ids(containers(state["previous"])) == old, "Прежние контейнеры изменились")
    new = containers(state["candidate"])
    require(ids(new) == state["new"], "Новые контейнеры изменились")
    phase(state, "restoring")
    stop(ids(new))
    atomic(ENV, Path(state["env"]).read_text())
    start_services(old)
    wait_for(lambda: core_check(old["core"], state["before"]), "прежнее ядро")
    if state.get("notice"):
        restore_notice(old["core"], state["notice"])
    docker("start", old["edge"], capture=True)
    wait_for(lambda: web_check(old, False), "прежний клиент", 30)
    if "backup" in old:
        docker("start", old["backup"], capture=True)
    if state.get("manual"):
        LAST.unlink(missing_ok=True)
    PENDING.unlink()
    sync_directory(STORE)
    print("Восстановлена версия", state["before"][:12], flush=True)


def project():
    config = docker("compose", "-f", "deploy/compose.yaml", "config", "--format", "json", capture=True)
    return json.loads(config)["name"]


def start_services(items):
    docker("start", items["postgres"], capture=True)
    wait_for(lambda: docker("exec", items["postgres"], "pg_isready", "-U", "kitsulan",
                            "-d", "kitsulan", capture=True) is not None, "PostgreSQL")
    docker("start", *(cid for name, cid in items.items() if name not in ("postgres", "edge", "backup")),
           capture=True)


def recover(state):
    if state["phase"] == "warning":
        restore_notice(state["old"]["core"], state["notice"])
        PENDING.unlink()
    else:
        require(state["phase"] != "opening", "Открытие уже началось. Проверьте состояние вручную")
        restore(state)


def update(args):
    require(not PENDING.exists(), "Сначала завершите восстановление через deploy/rollback.sh")
    run("deploy/check-alpha.sh")
    original = ENV.read_text()
    require(not re.search(r"^KITSUNEBI_SOURCE=", original, re.M), "Нужен штатный Kitsunebi")
    client_revisions = re.findall(r"^KITSULAN_CLIENT_DIR=\./web/([0-9a-f]{40})$", original, re.M)
    require(len(client_revisions) == 1, "Нужна установка А1")
    before = client_revisions[0]
    after = run("git", "rev-parse", "HEAD", capture=True)
    versions.sync()
    require(sp.run(["git", "merge-base", "--is-ancestor", before, after]).returncode == 0,
            "Для отката используйте deploy/rollback.sh")
    require(before != after, "Эта версия уже установлена")
    run("git", "diff", "--quiet", before, "--", "deploy/livekit", "deploy/monitoring/prometheus.yaml")
    previous = project()
    old = containers(previous)
    require(REQUIRED <= old.keys() <= REQUIRED | {"backup", "prometheus"}
            and all(c["State"]["Status"] == "running" for c in old.values()),
            "Проверьте состав и состояние сервисов одиночной установки")
    current = ids(old)
    overlays = edge_overlays(old["edge"])
    for service, destination in (("core", "/client"), ("edge", "/srv/client")):
        require(any(m["Destination"] == destination and m["Type"] == "bind"
                    and Path(m["Source"]).resolve() == (DEPLOY / "web" / before).resolve()
                    for m in old[service]["Mounts"]), "Проверьте путь к клиенту старой версии")
    require(core_check(current["core"], before) and web_check(current, False),
            "Прежняя версия не прошла проверку")
    previous_version = json.loads(docker("exec", current["core"], "curl", "-fs", "--max-time", "5",
                                         "http://localhost:4000/readyz", capture=True))["version"]
    require(versions.allow_upgrade(previous_version), "Версия вне диапазона обновления release.json")
    candidate = previous.split("-next-")[0] + "-next-" + secrets.token_hex(6)
    folder = STORE / candidate
    folder.mkdir()
    print("Новый проект", candidate, flush=True)
    saved, staged = folder / "old.env", folder / "new.env"
    atomic(saved, original)
    atomic(staged, setting(original, "COMPOSE_PROJECT_NAME", candidate))
    state = dict(env=str(saved), previous=previous, candidate=candidate, old=current,
                 before=before, after=after)
    profiles = [profile for name, profile in (("backup", "backup"), ("prometheus", "monitoring"))
                if name in old]
    env = dict(os.environ, COMPOSE_PROJECT_NAME=candidate, COMPOSE_PROFILES=",".join(profiles))
    run("deploy/build.sh", *(["--no-cache"] if args.no_cache else []), env=env)
    run("deploy/web.sh", env=dict(env, KITSULAN_WEB_ENV=str(staged)))
    require(not containers(candidate) and not docker("volume", "ls", "-q", "--filter",
            "name=^" + candidate + "_", capture=True), "Проект уже занят")
    docker("compose", "-p", candidate, "--env-file", str(staged), "-f", "deploy/compose.yaml", *overlays,
           "create", "--no-build", *old, env=env)
    new = containers(candidate)
    require(new.keys() == old.keys() and all(c["State"]["Status"] == "created" for c in new.values()),
            "Неожиданный состав новой установки")
    require(edge_overlays(new["edge"]) == overlays, "Изменилось подключение сертификатов Angie")
    pairs = volume_pairs(old, new)
    target = ids(new)
    state["new"] = target
    marker = DEPLOY / "web" / after / ".maintenance"
    atomic(marker, "closed\n")
    if "backup" in old:
        docker("exec", current["backup"], "backup.sh", "--quick")
    try:
        warn(current["core"], args.notice_seconds, state)
        require(ENV.read_text() == original and ids(containers(previous)) == current,
                "Установка изменилась во время сборки")
        phase(state, "stopping")
        stop({"edge": current["edge"]})
        image = new["edge"]["Image"]
        copy_data({"edge": pairs.pop("edge")}, image)
        docker("start", target["edge"], capture=True)
        wait_for(lambda: closed_edge(new), "запрет внешней записи", 30)
        if "notice" in state:
            restore_notice(current["core"], state["notice"])
            del state["notice"]
        stop({k: v for k, v in current.items() if k != "edge"})
        require(all(c["State"]["Status"] == "exited" for c in containers(previous).values()),
                "Не удалось остановить прежнюю версию")
        phase(state, "copying")
        copy_data(pairs, image)
        phase(state, "migrating")
        start_services(target)
        wait_for(lambda: core_check(target["core"], after, candidate=True), "новое ядро и шлюз")
        wait_for(lambda: web_check(target, True), "клиент и режим обслуживания", 30)
        require(ENV.read_text() == original, "Изменился deploy/.env")
        atomic(ENV, staged.read_text())
        phase(state, "opening")
        marker.unlink()
    except BaseException:
        if PENDING.exists():
            pending = json.loads(PENDING.read_text())
            if pending["phase"] != "opening":
                recover(pending)
            elif marker.is_file():
                restore(pending)
        raise
    sync_directory(marker.parent)
    PENDING.replace(LAST)
    sync_directory(STORE)
    if "backup" in new:
        docker("start", target["backup"], capture=True)
    wait_for(lambda: web_check(target, False), "публичный клиент", 30)
    print("Открыта версия", after[:12])


def rollback(args):
    record = PENDING if PENDING.exists() else LAST
    require(record.exists(), "Нет сохранённого обновления")
    state = json.loads(record.read_text())
    print(state["previous"], state["before"], "→", state["candidate"], state["after"],
          state["phase"] if record == PENDING else "open")
    if args.status:
        return
    if record == PENDING and state["phase"] != "opening":
        recover(state)
        return
    require(args.accept_data_loss, "Новые записи останутся только на отключённых томах. Нужен --accept-data-loss")
    require(project() == state["candidate"] and ids(containers(state["candidate"])) == state["new"]
            and ENV.read_text() == Path(state["env"]).with_name("new.env").read_text(),
            "Установка изменилась после открытия")
    state["manual"] = True
    restore(state)


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="action", required=True)
    install = commands.add_parser("update")
    install.add_argument("--notice-seconds", type=int, default=300)
    install.add_argument("--no-cache", action="store_true")
    undo = commands.add_parser("rollback")
    undo.add_argument("--status", action="store_true")
    undo.add_argument("--accept-data-loss", action="store_true")
    args = parser.parse_args()
    os.chdir(ROOT)
    os.umask(0o077)
    STORE.mkdir(exist_ok=True)
    with (STORE / "release.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        require(not any(os.environ.get(key) for key in ("COMPOSE_PROJECT_NAME", "KITSULAN_CLIENT_DIR",
                "COMPOSE_FILE", "COMPOSE_ENV_FILES", "KITSUNEBI_SOURCE",
                "KITSULAN_DB_PASSWORD", "KITSULAN_DB_APP_PASSWORD")), "Используйте только deploy/.env")
        if args.action == "update":
            require(args.notice_seconds >= 0, "Интервал не может быть отрицательным")
            update(args)
        else:
            rollback(args)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, sp.SubprocessError, ValueError, KeyError) as error:
        print("А3:", error, file=sys.stderr)
        sys.exit(1)
