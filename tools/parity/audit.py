"""Static inventory, not a feature completion score. Requires local Git clones."""
import argparse
from collections import Counter
from pathlib import Path
import re
import subprocess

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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fluxer", type=Path, default=ROOT.parent / "fluxer")
    parser.add_argument("--base", default="58062ed2e")
    parser.add_argument("--ref", default="f10acbd29")
    parser.add_argument("--tsv", type=Path)
    args = parser.parse_args()

    def upstream(ref):
        return endpoints(subprocess.check_output(
            ["git", "-C", str(args.fluxer), "show", f"{ref}:fluxer_app/src/{ENDPOINTS}"], text=True))

    old, new, local = upstream(args.base), upstream(args.ref), endpoints((SRC / ENDPOINTS).read_text())
    refs = Counter()
    tracked = subprocess.check_output(["git", "ls-files", "-z", "--", "*.ts", "*.tsx"], cwd=SRC)
    for name in tracked.decode().split("\0"):
        path = SRC / name
        if path.suffix in (".ts", ".tsx") and not path.name.endswith(".d.ts"):
            refs.update(set(re.findall(r"\bEndpoints\.([A-Z][A-Z_0-9]+)", path.read_text())))
    rpc_inventory()
    bridge = routes()
    caps = (SRC / "kitsulan/Capabilities.ts").read_text()
    flags = re.findall(r"^\s*\w+: (true|false),", caps, re.M)
    print("Capabilities", dict(Counter(flags)), "getters", len(re.findall(r"^\s*get \w+\(", caps, re.M)))
    print("Bridge", len(bridge), "method/path pairs,", len({p for _, p, _ in bridge}), "patterns")
    print("Upstream", len(old), "->", len(new), "added", len(new.keys()-old.keys()),
          "removed", len(old.keys()-new.keys()), "changed paths", sum(old[k]!=new[k] for k in old.keys() & new.keys()))
    rows = ["key\tbase\tupstream\tlocal\tlocal_ref_files\tbridge_candidates"]
    hits = Counter()
    for key in sorted(old.keys() | new.keys() | local.keys()):
        path = local.get(key, "")
        matches = [f"{m}:{mod}" for m, p, mod in bridge if accepts(p, path)]
        if key in local:
            hits["candidate" if matches else "no_candidate"] += 1
            if refs[key]:
                hits["used_candidate" if matches else "used_no_candidate"] += 1
        rows.append("\t".join((key, old.get(key, ""), new.get(key, ""), path, str(refs[key]), ",".join(matches))))
    print("Local", len(local), dict(hits))
    if args.tsv:
        args.tsv.write_text("\n".join(rows) + "\n")


if __name__ == "__main__":
    main()
