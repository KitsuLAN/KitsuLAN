"""List branding candidates in KitsuLAN web sources, not a count of UI defects."""
import argparse
from collections import Counter
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCES = (
    "clients/desktop/src", "clients/desktop/index.html", "clients/desktop/release.html",
    "clients/desktop/scripts/build", "clients/packages/constants/src",
    "clients/packages/instance_bootstrap/src", "services/core/lib/kitsulan_web",
    "services/core/priv/static/passkey", "services/core/assets",
)
PATTERNS = {
    "color": re.compile(r"(?:#|0x)(?:4641d9|5865f2|5058cc|161823|222534)\b|\b(?:70[, ]+65[, ]+217|88[, ]+101[, ]+242)\b", re.I),
    "destination": re.compile(r"\bfluxer(?:status)?\.(?:app|com|dev|gg|gift|tools|media|net|zone)\b|\bcom\.fluxer\b|id6761338365\b", re.I),
    "copy": re.compile(r"""(?:\bmessage:\s*|\b(?:title|aria-label|alt|placeholder)=|\bexport const \w+\s*=\s*)['"`].*?\bFluxer\b|>[^<>]*\bFluxer\b[^<>]*<"""),
    "ru": re.compile(r'^msgstr ".*\bFluxer\b'),
}


def candidates():
    files = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *SOURCES],
        cwd=ROOT, text=True,
    )
    for path in sorted(files.split("\0")):
        file = ROOT / path
        if not file.is_file() or file.name.endswith(".d.ts") or "__tests__" in file.parts:
            continue
        if file.stem.endswith((".test", ".spec")):
            continue
        if file.suffix not in {".ts", ".tsx", ".js", ".mjs", ".css", ".ex", ".html", ".heex", ".po"}:
            continue
        if file.suffix == ".po" and file.parent.name != "ru":
            continue
        skip_comment = False
        for line_no, line in enumerate(file.read_text().splitlines(), 1):
            line = line.strip()
            if skip_comment and line:
                skip_comment = False
                continue
            if line == "comment:":
                skip_comment = True
                continue
            if line.startswith(("//", "/*", "* ", "# ", "import ", "comment:", "<!--")):
                continue
            if file.suffix == ".po":
                if PATTERNS["ru"].search(line):
                    yield "ru", path, line_no, line
                continue
            for name in ("color", "destination", "copy"):
                if PATTERNS[name].search(line):
                    yield name, path, line_no, line


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list", choices=PATTERNS, help="print matching lines for one category")
    args = parser.parse_args()
    totals = Counter()
    for name, path, number, line in candidates():
        totals[name] += 1
        if name == args.list:
            print(f"{path}:{number} {line[:160]}")
    for name in PATTERNS:
        print(f"{name} {totals[name]}")


if __name__ == "__main__":
    main()
