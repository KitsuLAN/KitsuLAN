#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Delay generation until the first mirror pass. Measure only the actual worker."""
import json
import os
from pathlib import Path
import resource
import subprocess
import sys
import time

root = Path(os.environ["PILOT_DIR"])
role = os.environ["PILOT_ROLE"]
if role == "origin":
    (root/"generating").touch()
    for _ in range(600):
        if (root/"generate").exists():
            break
        time.sleep(.1)
    else:
        sys.exit(2)
start = time.monotonic()
code = subprocess.call([os.environ["PILOT_BINARY"], *sys.argv[1:]])
usage = resource.getrusage(resource.RUSAGE_CHILDREN)
report = dict(mode=sys.argv[1], exit=code, ms=(time.monotonic()-start)*1000,
              cpu_ms=(usage.ru_utime+usage.ru_stime)*1000,
              max_rss_bytes=usage.ru_maxrss*(1 if sys.platform=="darwin" else 1024),
              work_bytes=sum(f.stat().st_size for f in Path.cwd().iterdir() if f.is_file()))
(root/(role+"."+sys.argv[1]+".worker")).write_text(json.dumps(report))
sys.exit(code)
