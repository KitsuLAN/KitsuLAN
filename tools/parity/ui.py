"""List source paths affected by the 12 UI changes in the December audit."""
import argparse
from collections import Counter
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
UPSTREAM = "fluxer_app/src/"
CLIENT = "clients/desktop/src/"
BASE = "58062ed2e"
TARGET = "f10acbd29"
CHANGES = {
    4610: "4a7ee3c72", 4574: "95db90d5d", 4567: "e1bb3d842", 4535: "629011662",
    4514: "45daad4ce", 4406: "095097257", 4377: "20166e2db", 4356: "8543560a0",
    4745: "cbb58203c", 4730: "ac0f77f76", 4718: "093f72980", 4674: "58c98325b",
}


def git(repo, *args):
    return subprocess.check_output(["git", "-C", repo, *args], text=True)


def blobs(repo, ref, prefix):
    result = {}
    for entry in git(repo, "ls-tree", "-rz", ref, "--", prefix).split("\0"):
        if entry:
            meta, path = entry.split("\t", 1)
            result[path[len(prefix):]] = meta.split()[2]
    if not result:
        raise ValueError(f"No files at {ref}:{prefix}")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fluxer", type=Path, default=ROOT.parent / "fluxer")
    parser.add_argument("--client", default="HEAD", help="KitsuLAN Git revision")
    parser.add_argument("--paths", action="store_true")
    args = parser.parse_args()
    base = blobs(args.fluxer, BASE, UPSTREAM)
    target = blobs(args.fluxer, TARGET, UPSTREAM)
    local = blobs(ROOT, args.client, CLIENT)
    labels = ("target", "base", "other", "absent")
    print("PR", *labels, sep="\t")
    for pr, rev in CHANGES.items():
        paths = git(args.fluxer, "diff", "--name-only", "-z", rev + "^", rev,
                    "--", UPSTREAM).split("\0")
        counts = Counter()
        for name in paths:
            path = name[len(UPSTREAM):]
            if path not in target or path.startswith("locales/") or not path.endswith((".ts", ".tsx", ".css")):
                continue
            if path not in local:
                label = "absent"
            elif local[path] == target[path]:
                label = "target"
            elif local[path] == base.get(path):
                label = "base"
            else:
                label = "other"
            counts[label] += 1
            if args.paths:
                print(pr, label, path, sep="\t")
        print(pr, *(counts[k] for k in labels), sep="\t")


if __name__ == "__main__":
    main()
