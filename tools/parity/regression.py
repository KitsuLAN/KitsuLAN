"""Prepare and check the single-build B5 acceptance report. Only --fresh probes local services."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys

import ui

ROOT = Path(__file__).resolve().parents[2]
FLUXER = "f10acbd29c3c987278cf8de975635f8102a11add"
UI_CASES = {
    "#4610": "Участник включает меню на устройстве. «Никогда» скрывает внешние счётчики, позиция в чате сохраняется.",
    "#4574": "Участник выносит звонок. Чат доступен по правам, фокус и прежний режим восстанавливаются.",
    "#4567": "Получатель отвечает с клавиатуры, игнорирует вызов, смахивает мобильный баннер. Тихий режим не звонит.",
    "#4535": "Инициатор запускает голос и видео с Shift в ЛС и группе. Нет оповещения. Обычный клик требует подтверждения.",
    "#4406": "Зритель скрывает превью на одном устройстве. Подписки и публикация автора не меняются.",
    "#4356": "Модератор ищет бан по полному ID с пробелами. Неполный ID не находит запись. Изменения видны без перезагрузки.",
    "#4674": "Администратор ставит заявки каталога на паузу. Владелец не может подать или изменить заявку, отзыв и рассмотрение работают.",
    "#4718": "Пользователь вводит PIN физического ключа в браузере и Tauri. Подсказка о касании доступна без дублирования, отмена работает.",
}
EXTRA = {
    "6.1": "Сравнить явный выход с немедленным переходом и перезагрузку во время разговора. Reconnect нужен только во втором случае.",
    "6.4": "Остановить временные LiveKit. Проверить ошибку, первый старт после запуска и повтор после восстановления. Отказать камере на устройстве.",
    "3.5": "Проверить ошибочную и правильную публичную TXT-запись, убрать запись после теста.",
    "4.4": "Проверить доставку при закрытом клиенте и на заблокированном экране, включая пересылку NSFW.",
    "5.2": "Проверить RESUME, отзыв прав и OAuth2 с публичным и серверным приложениями, ротацией и отзывом токенов.",
    "#4377": "Прослушать VoiceOver или NVDA при входе, в канале, ответах, вложениях и звонке.",
    "#4514": "Проверить также системный жест, избранное и установленную PWA на телефоне.",
}
STATES = ("pending", "blocked", "failed", "passed", "accepted_difference")


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def plan(revision):
    require(git("rev-parse", "--is-shallow-repository") == "false", "Нужна полная история Git")
    sha = git("rev-parse", "--verify", "--end-of-options", revision + "^{commit}")
    spec = json.loads(git("show", sha + ":release.json"))
    text = git("show", sha + ":docs/PARITY_B5.md")
    require(FLUXER in text and FLUXER.startswith(ui.TARGET), "Проверьте срез Fluxer")
    rows = text.split("## 31 исходный сценарий\n", 1)[1].split("## Как повторить", 1)[0]
    cases = {}
    files = set(git("ls-tree", "-r", "--name-only", sha).splitlines())
    for line in rows.splitlines():
        if not re.match(r"^\| [#0-9]", line):
            continue
        key, scenario, links = (s.strip() for s in line.strip("|").split("|"))
        paths = re.findall(r"\]\(\.\./([^)]+)\)", links)
        require(key not in cases and paths and set(paths) <= files, f"Дубликат или нет теста для {key}")
        cases[key] = (scenario, paths)
    require(not cases.keys() & UI_CASES.keys(), "Повтор интерфейсного сценария")
    cases.update({k: (v, ["docs/PARITY_UI.md"]) for k, v in UI_CASES.items()})
    expected = {f"{i}.{j}" for i, size in enumerate((8, 7, 5, 5, 3, 3), 1) for j in range(1, size + 1)}
    expected.update("1.9 1.10 1.11а 1.11б 1.11в 1.12 2.3.2 3.1.6 6.4".split())
    expected.update(f"#{pr}" for pr in ui.CHANGES)
    require(cases.keys() == expected, f"Расхождения в Б5: {sorted(cases.keys() ^ expected)}")
    return {
        "target": {"fluxer": FLUXER, "revision": sha, "build": git("rev-list", "--count", sha),
                   "version": spec["version"], "kitsunebi": spec["kitsunebi"], "kitsunebi-core": spec["kitsunebi-core"]},
        "cases": {k: {"scenario": (s + " " + EXTRA.get(k, "")).strip(), "references": refs,
                      "status": "pending", "observed": "", "evidence": ""}
                  for k, (s, refs) in cases.items()},
    }


def check_stand(target, web, cores):
    common = {"version": target["version"], "build_number": target["build"]}
    commit = target["revision"][:12]
    node = target["kitsunebi"]
    sdk = target["kitsunebi-core"]["version"]
    problems = []

    def compare(name, actual, wanted):
        for key, value in wanted.items():
            if actual.get(key) != value:
                problems.append(f"{name}.{key} ожидается {value}")

    require(len(cores) == 3, "Для fresh нужны три ответа readyz")
    compare("web", web, dict(common, build=commit, core_version=sdk))
    for i, core in enumerate(cores, 1):
        compare(f"core{i}", core, dict(common, commit=commit, status="ready", dirty=False,
                                      cluster="ok", database="ok", files="ok", voice="ok"))
        compare(f"core{i}.files", core.get("health", {}).get("files", {}),
                dict(node_version=node["version"], node_build=str(node["build"]),
                     node_commit=node["revision"][:12], core_version=sdk))
    require(not problems, "\n".join(problems))


def fresh():
    def fetch(url, *prefix):
        return json.loads(subprocess.check_output(
            [*prefix, "curl", "-q", "--noproxy", "*", "-sS", "--max-time", "10", url],
            timeout=15, text=True))

    # Compose can allocate new replica numbers when it recreates the cluster.
    names = subprocess.check_output([
        "docker", "ps", "--filter", "label=com.docker.compose.project=kitsulan-fresh",
        "--filter", "label=com.docker.compose.service=core", "--format", "{{.Names}}",
    ], text=True, timeout=30).splitlines()
    require(len(set(names)) == len(names) == 3 and
            all(re.fullmatch(r"kitsulan-fresh-core-[0-9]+", name) for name in names),
            "Ожидаются три работающих ядра проекта kitsulan-fresh")
    web = fetch("http://localhost:4100/kitsulan-build.json")
    cores = [fetch("http://localhost:4000/readyz", "docker", "exec", name)
             for name in sorted(names)]
    return web, cores


def results(report, template, folder):
    require(report["target"] == template["target"], "Сборка или эталон изменились")
    cases = report["cases"]
    require(cases.keys() == template["cases"].keys(), "Изменился состав сценариев")
    counts = Counter()
    for key, row in cases.items():
        original = template["cases"][key]
        require(all(row[k] == original[k] for k in ("scenario", "references")), f"{key}: изменён сценарий")
        state = row["status"]
        require(state in STATES, f"{key}: неизвестный статус")
        if state != "pending":
            require(isinstance(row["observed"], str) and row["observed"].strip(),
                    f"{key}: нужен результат или причина")
        if state in ("passed", "accepted_difference", "failed"):
            path = (folder / row["evidence"]).resolve()
            require(folder.resolve() in path.parents and path.suffix == ".md" and path.is_file()
                    and path.read_text().strip(), f"{key}: нужен локальный протокол .md")
        counts[state] += 1
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["init", "status", "stand", "check"])
    parser.add_argument("report", type=Path)
    parser.add_argument("--revision", default="HEAD")
    parser.add_argument("--web", type=Path)
    parser.add_argument("--fresh", action="store_true", help="Проверить локальный fresh напрямую")
    parser.add_argument("--ready", type=Path, action="append", default=[])
    args = parser.parse_args()
    if args.fresh and (args.web or args.ready or args.action not in ("stand", "check")):
        parser.error("--fresh доступен для stand и check без файлов ответов")
    template = plan(args.revision)
    if args.action == "init":
        with args.report.open("x") as f:
            json.dump(template, f, ensure_ascii=False, indent=2)
            f.write("\n")
    report = json.loads(args.report.read_text())
    counts = results(report, template, args.report.parent)
    print(template["target"]["revision"], "·", template["target"]["build"], dict(counts))
    if args.fresh:
        check_stand(template["target"], *fresh())
    elif args.action in ("stand", "check"):
        require(args.web and args.ready, "Укажите --web и --ready для каждого ядра")
        require(len({p.resolve() for p in args.ready}) == 3, "Нужны отдельные файлы трёх ядер")
        check_stand(template["target"], json.loads(args.web.read_text()),
                    [json.loads(p.read_text()) for p in args.ready])
    if args.action in ("stand", "check"):
        print("Версии и готовность проверены")
    if args.action == "check":
        require(not any(counts[s] for s in ("pending", "failed", "blocked")), "Прогон не завершён")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, TypeError, IndexError, AttributeError, OSError, subprocess.SubprocessError) as e:
        sys.exit(str(e))
