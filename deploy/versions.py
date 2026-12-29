"""Матрица выпуска KitsuLAN. Работает без сети и сторонних пакетов."""
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SPEC = json.loads((ROOT / "release.json").read_text())
VERSION = SPEC["version"]
NODE = SPEC["kitsunebi"]
LIB = SPEC["kitsunebi-core"]


def parse(version):
    number = r"(0|[1-9][0-9]*)"
    match = re.fullmatch(r"\.".join([number] * 3) + r"(?:-(alpha|beta|rc)\.([1-9][0-9]*))?", version)
    if not match:
        raise ValueError(f"Недопустимая версия {version!r}")
    major, minor, patch, stage, seq = match.groups()
    return int(major), int(minor), int(patch), ("alpha", "beta", "rc", None).index(stage), int(seq or 0)


def display(version, count, sha):
    major, minor, patch, stage, seq = parse(version)
    suffix = f" · {('Alpha', 'Beta', 'Rc')[stage]} {seq}" if seq else ""
    return f"{major}.{minor}.{patch}.{int(count):04d}{suffix} · {sha[:8]}"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def number():
    if git("rev-parse", "--is-shallow-repository") != "false":
        raise ValueError("Для номера сборки нужна полная история Git")
    return git("rev-list", "--count", "HEAD")


def allow_upgrade(previous):
    return parse(SPEC["upgrade_from"]) <= parse(previous) <= parse(VERSION)


def node_matches(node):
    return (node.get("core_version") == LIB["version"]
            and node.get("node_version") == NODE["version"]
            and node.get("node_build") == str(NODE["build"])
            and node.get("node_commit") == NODE["revision"][:12])


def compatible(ready, web, count):
    node = ready.get("health", {}).get("files", {})
    return (ready.get("version") == web.get("version") == VERSION
            and ready.get("build_number") == web.get("build_number") == count
            and web.get("core_version") == LIB["version"] and node_matches(node))


def sync(write=False):
    parse(VERSION)
    if not allow_upgrade(VERSION):
        raise ValueError("Минимальная версия выше целевой")
    for item in (NODE, LIB):
        parse(item["version"])
        if not re.fullmatch("[a-f0-9]{40}", item["revision"]) or item["build"] < 1:
            raise ValueError("Проверьте SHA и номер сборки")
    stale = []

    def field(name, pattern, value, generated=True):
        path = ROOT / name
        original = path.read_text()
        updated, matches = re.subn(pattern, lambda m: m[1] + value, original, flags=re.M)
        if matches != 1:
            raise ValueError(f"Не найдено единственное поле версии в {name}")
        if original != updated:
            if write and generated:
                path.write_text(updated)
            else:
                stale.append(name)

    field("services/core/mix.exs", r'^( +version: ")[^"]+', VERSION)
    for name in ("clients/desktop/package.json", "clients/tauri/tauri.conf.json"):
        field(name, r'^(\s*"version": ")[^"]+', VERSION)
    for crate, folder in (("kitsulan-client-core", "core"), ("kitsulan-tauri", "tauri")):
        field(f"clients/{folder}/Cargo.toml", r'^(version = ")[^"]+', VERSION)
        field("clients/Cargo.lock", rf'^(name = "{crate}"\nversion = ")[^"]+', VERSION)
    field("deploy/helm/kitsulan/Chart.yaml", r'^(appVersion: ")[^"]+', VERSION)
    field("deploy/compose.yaml", r'(https://github.com/KitsuLAN/kitsunebi.git#)[a-f0-9]{40}', NODE["revision"])
    field("deploy/compose.yaml", r'^( +KITSUNEBI_SDK_REVISION: ")[a-f0-9]{40}', LIB["revision"])
    field("clients/core/Cargo.toml", r'^(kitsunebi-core = ).+$',
          '{ git = "https://github.com/KitsuLAN/kitsunebi-core", version = "=%s", rev = "%s" }'
          % (LIB["version"], LIB["revision"]))
    field("clients/Cargo.lock", r'^(name = "kitsunebi-core"\nversion = ")[^"]+', LIB["version"], False)
    field("clients/Cargo.toml", r'^(kitsunebi-http = \{ git = "https://github.com/KitsuLAN/kitsunebi-core", rev = ")[a-f0-9]{40}',
          LIB["revision"])
    for crate in ("kitsunebi-core", "kitsunebi-delta", "kitsunebi-http"):
        field("clients/Cargo.lock", rf'^(name = "{crate}"\nversion = "[^"]+"\nsource = "git\+https://github.com/KitsuLAN/kitsunebi-core\?rev=)[^"]+',
              "{revision}#{revision}".format(**LIB), False)
    if stale:
        raise ValueError("Рассинхронизация с release.json. Проверьте --sync и Cargo.lock: " + ", ".join(stale))


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--build"]:
            sync()
            print(VERSION, number(), NODE["revision"][:12], NODE["version"], NODE["build"])
            sys.exit(0)
        if sys.argv[1:] not in ([], ["--sync"], ["--check"]):
            sys.exit("versions.py [--sync | --check]")
        sync(sys.argv[1:] == ["--sync"])
        if len(sys.argv) == 1:
            print("KitsuLAN", display(VERSION, number(), git("rev-parse", "HEAD")))
            for name in ("kitsunebi", "kitsunebi-core"):
                item = SPEC[name]
                print(name, display(item["version"], item["build"], item["revision"]))
    except ValueError as exc:
        sys.exit(str(exc))
