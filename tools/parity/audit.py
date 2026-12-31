"""Static inventory, not a feature completion score. Requires local Git clones."""
import argparse
from collections import Counter, defaultdict
from pathlib import Path
import re
import subprocess

if __package__:
    from .screens import INDIRECT, SCREENS, concrete_paths
else:
    from screens import INDIRECT, SCREENS, concrete_paths

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "clients/desktop/src"
ENDPOINTS = "features/app/constants/Endpoints.ts"


def endpoints(source):
    result = {}
    chunks = re.split(r"^\t([A-Z][A-Z_0-9]+):", source, flags=re.M)
    for name, body in zip(chunks[1::2], chunks[2::2]):
        paths = re.findall(r"['`](/[^'`]+)['`]", body)
        if name in result or len(paths) != 1:
            raise ValueError(f"Check manually: {name} {paths}")
        result[name] = re.sub(r"\$\{[^}]+\}", ":", paths[0].split("?")[0])
    if not result:
        raise ValueError("Empty inventory, check source format")
    return result


def routes():
    result = []
    rest = SRC / "kitsulan/rest"
    registry = (rest / "Routes.ts").read_text()
    for module in re.findall(r"from '@app/kitsulan/rest/(\w+Routes)'", registry):
        source = (rest / (module + ".ts")).read_text()
        constants = dict(re.findall(r"const (\w+) = '(/[^']+)';", source))
        calls = re.findall(r"\broute\(\s*'([A-Z]+)',\s*(?:'(/[^']+)'|(\w+))", source)
        if len(calls) != len(re.findall(r"\broute\(", source)):
            raise ValueError(module)
        for method, path, key in calls:
            result.append((method, re.sub(r":\w+", ":", path or constants[key]), module))
    if not result:
        raise ValueError("Empty inventory, check source format")
    return result


def rpc_inventory():
    clients = (SRC / "kitsulan/rpc/KitsulanApi.ts").read_text()
    count = services = 0
    for path in sorted((ROOT / "proto/kitsulan").glob("*/v1/*.proto")):
        methods = set(re.findall(r"^  rpc (\w+)", path.read_text(), re.M))
        if not methods:
            continue
        service = re.search(r"^service (\w+)", path.read_text(), re.M)[1]
        source = (ROOT / f"services/core/lib/kitsulan_web/rpc/{path.stem}_service.ex").read_text()
        registered = set(re.findall(r'^  rpc\s+"(\w+)"', source, re.M))
        if methods != registered or f"createClient({service}," not in clients:
            raise ValueError(f"{service}: check client and RPC names {methods ^ registered}")
        count += len(methods)
        services += 1
    if not services:
        raise ValueError("No RPC services found")
    print("Matching RPC names", count, "services", services)


def accepts(template, path):
    return bool(path) and re.fullmatch(re.escape(template).replace(":", "[^/]+"), path)


def references(source):
    for match in re.finditer(r"\bEndpoints\.([A-Z][A-Z_0-9]+)", source):
        prefix = source[max(0, match.start() - 230):match.start()]
        verb = re.search(r"\.(get|put|post|patch|delete|head)(?:<[^;]*?>)?\(\s*$", prefix)
        explicit = re.search(r"method: '([A-Z]+)'[^}]*$", prefix)
        if verb or explicit:
            yield match[1], (verb or explicit)[1].upper()
        else:
            for method in INDIRECT.get(match[1], "?").split():
                yield match[1], method


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fluxer", type=Path, default=ROOT.parent / "fluxer")
    parser.add_argument("--base", default="58062ed2e")
    parser.add_argument("--ref", default="f10acbd29")
    parser.add_argument("--tsv", type=Path)
    parser.add_argument("--check", action="store_true", help="Fail on unreviewed calls or stale screen mappings")
    args = parser.parse_args()

    def upstream(ref):
        return endpoints(subprocess.check_output(
            ["git", "-C", str(args.fluxer), "show", f"{ref}:fluxer_app/src/{ENDPOINTS}"], text=True))

    old, new, local = upstream(args.base), upstream(args.ref), endpoints((SRC / ENDPOINTS).read_text())
    refs = defaultdict(set)
    methods = defaultdict(set)
    screens = {}
    reviewed = set()
    for group, names in SCREENS.items():
        for item in names.split():
            verbs, key = item.split(":")
            if key in screens:
                raise ValueError(f"Duplicate screen assignment: {key}")
            screens[key] = group
            reviewed.update((key, verb) for verb in verbs.split("/"))
    tracked = subprocess.check_output(["git", "ls-files", "-z", "--", "*.ts", "*.tsx"], cwd=SRC)
    for name in tracked.decode().split("\0"):
        path = SRC / name
        if path.is_file() and path.suffix in (".ts", ".tsx") and not path.name.endswith(".d.ts"):
            for key, method in references(path.read_text()):
                refs[key].add(name)
                methods[key].add(method)
    if refs.keys() - local.keys():
        raise ValueError(f"Unknown Endpoints keys: {refs.keys() - local.keys()}")
    rpc_inventory()
    bridge = routes()
    caps = (SRC / "kitsulan/Capabilities.ts").read_text()
    flags = re.findall(r"^\s*\w+: (true|false),", caps, re.M)
    print("Capabilities", dict(Counter(flags)), "getters", len(re.findall(r"^\s*get \w+\(", caps, re.M)))
    print("Bridge", len(bridge), "method/path pairs,", len({p for _, p, _ in bridge}), "patterns")
    print("Upstream", len(old), "->", len(new), "added", len(new.keys()-old.keys()),
          "removed", len(old.keys()-new.keys()), "changed paths", sum(old[k]!=new[k] for k in old.keys() & new.keys()))
    rows = ["key\tbase\tupstream\tlocal\tlocal_ref_files\tbridge_candidates\tfiles\tmethods\tmissing_methods\tscreen"]
    missing = set()
    unknown = set()
    hits = Counter()
    for key in sorted(old.keys() | new.keys() | local.keys()):
        path = local.get(key, "")
        matches = [f"{m}:{mod}" for m, p, mod in bridge if accepts(p, path)]
        if key in local:
            hits["candidate" if matches else "no_candidate"] += 1
            if refs[key]:
                hits["used_candidate" if matches else "used_no_candidate"] += 1
        gaps = []
        for method in sorted(methods[key]):
            if method == "?":
                unknown.add(key)
            for concrete in concrete_paths(key, method, path):
                if not any(m == method and accepts(t, concrete) for m, t, _ in bridge):
                    gaps.append(f"{method} {concrete}")
                    missing.add((key, method))
        rows.append("\t".join((key, old.get(key, ""), new.get(key, ""), path, str(len(refs[key])),
                               ",".join(matches), ",".join(sorted(refs[key])), ",".join(sorted(methods[key])),
                               ",".join(gaps), screens.get(key, ""))))
    print("Local", len(local), dict(hits))
    print("By method", sum(bool(v) for v in methods.values()), "used keys,", len({key for key, _ in missing}),
          "with gaps,", len(set(screens.values())), "reviewed groups")
    if args.tsv:
        args.tsv.write_text("\n".join(rows) + "\n")

    if args.check and (unknown or missing != reviewed):
        raise SystemExit(f"Unknown verbs {sorted(unknown)}, unreviewed {sorted(missing - reviewed)}, "
                         f"stale {sorted(reviewed - missing)}")


if __name__ == "__main__":
    main()
