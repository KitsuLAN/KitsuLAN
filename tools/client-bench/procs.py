#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Память и процессор приложения на macOS — для бюджета клиента (§ 8.1 плана, Р333).

Приложение — главный процесс (по подстроке пути, `--match`) и все процессы, за которые он «отвечает»
(`responsibility_get_pid_responsible_for_pid`): у KitsuLAN.app это процессы WebKit (WebContent, GPU,
Networking), у Discord — помощники Electron. Память — `phys_footprint` (как «Память» в Мониторе
системы), процессор — время из `proc_pid_rusage`, в процентах одного ядра. Раз в `--interval` секунд,
`--seconds` секунд подряд; итог — JSON в stdout, по строке на замер — в `--csv`.

    python3 -I tools/client-bench/procs.py --match KitsuLAN.app/Contents/MacOS/kitsulan-tauri --seconds 300
"""

import argparse
import ctypes
import json
import statistics
import subprocess
import sys
import time

LIB = ctypes.CDLL("/usr/lib/libSystem.B.dylib")

RESPONSIBLE = LIB.responsibility_get_pid_responsible_for_pid
RESPONSIBLE.argtypes = [ctypes.c_int]
RESPONSIBLE.restype = ctypes.c_int


class RusageInfoV2(ctypes.Structure):
    _fields_ = [("ri_uuid", ctypes.c_uint8 * 16)] + [
        (name, ctypes.c_uint64)
        for name in (
            "ri_user_time",
            "ri_system_time",
            "ri_pkg_idle_wkups",
            "ri_interrupt_wkups",
            "ri_pageins",
            "ri_wired_size",
            "ri_resident_size",
            "ri_phys_footprint",
            "ri_proc_start_abstime",
            "ri_proc_exit_abstime",
            "ri_child_user_time",
            "ri_child_system_time",
            "ri_child_pkg_idle_wkups",
            "ri_child_interrupt_wkups",
            "ri_child_pageins",
            "ri_child_elapsed_abstime",
            "ri_diskio_bytesread",
            "ri_diskio_byteswritten",
        )
    ]


RUSAGE_INFO_V2 = 2
PROC_PID_RUSAGE = LIB.proc_pid_rusage
PROC_PID_RUSAGE.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.POINTER(RusageInfoV2)]
PROC_PID_RUSAGE.restype = ctypes.c_int


class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


_timebase = Timebase()
LIB.mach_timebase_info(ctypes.byref(_timebase))
# Время процессора в rusage — в единицах mach; в наносекунды.
TICK_NS = _timebase.numer / _timebase.denom


def all_pids():
    out = subprocess.run(["ps", "-axo", "pid=,args="], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        pid, _, args = line.strip().partition(" ")
        yield int(pid), args


def main_pid(match):
    pids = [pid for pid, args in all_pids() if match in args]
    return min(pids) if pids else None


def family(root):
    return [pid for pid, _ in all_pids() if pid == root or RESPONSIBLE(pid) == root]


def usage(pid):
    info = RusageInfoV2()
    if PROC_PID_RUSAGE(pid, RUSAGE_INFO_V2, ctypes.byref(info)) != 0:
        return None
    cpu_ns = (info.ri_user_time + info.ri_system_time) * TICK_NS
    return info.ri_phys_footprint, cpu_ns, info.ri_pkg_idle_wkups + info.ri_interrupt_wkups


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--match", required=True, help="подстрока пути главного процесса")
    parser.add_argument("--seconds", type=float, default=300)
    parser.add_argument("--interval", type=float, default=1)
    parser.add_argument("--csv", help="файл замеров по строке")
    parser.add_argument("--label", default="")
    args = parser.parse_args()

    root = main_pid(args.match)
    if root is None:
        sys.exit(f"нет процесса: {args.match}")

    previous = {}
    rows = []
    started = time.monotonic()
    last = started
    while time.monotonic() - started < args.seconds:
        pids = family(root)
        now = time.monotonic()
        memory = 0
        cpu_delta = 0.0
        wakeups_delta = 0
        for pid in pids:
            sample = usage(pid)
            if sample is None:
                continue
            footprint, cpu_ns, wakeups = sample
            memory += footprint
            if pid in previous:
                cpu_delta += cpu_ns - previous[pid][0]
                wakeups_delta += wakeups - previous[pid][1]
            previous[pid] = (cpu_ns, wakeups)
        elapsed = now - last
        last = now
        rows.append(
            {
                "t": round(now - started, 2),
                "processes": len(pids),
                "memory_mb": round(memory / 1024 / 1024, 1),
                "cpu_pct": round(cpu_delta / (elapsed * 1e9) * 100, 2) if elapsed > 0 else 0,
                "wakeups_per_s": round(wakeups_delta / elapsed, 1) if elapsed > 0 else 0,
            }
        )
        time.sleep(max(0.0, args.interval - (time.monotonic() - now)))

    # Первая строка — без приращения процессора.
    body = rows[1:] if len(rows) > 1 else rows
    if args.csv:
        with open(args.csv, "w", encoding="utf-8") as file:
            file.write("t,processes,memory_mb,cpu_pct,wakeups_per_s\n")
            for row in rows:
                file.write(f"{row['t']},{row['processes']},{row['memory_mb']},{row['cpu_pct']},{row['wakeups_per_s']}\n")
    memory = [row["memory_mb"] for row in body]
    cpu = [row["cpu_pct"] for row in body]
    wakeups = [row["wakeups_per_s"] for row in body]
    print(
        json.dumps(
            {
                "label": args.label,
                "match": args.match,
                "pid": root,
                "seconds": args.seconds,
                "samples": len(body),
                "processes": body[-1]["processes"] if body else 0,
                "memory_mb": {"median": statistics.median(memory), "max": max(memory), "last": memory[-1]},
                "cpu_pct": {"mean": round(statistics.mean(cpu), 2), "median": statistics.median(cpu), "max": max(cpu)},
                "wakeups_per_s": {"mean": round(statistics.mean(wakeups), 1)},
            },
            ensure_ascii=False,
        )
    )


if __name__ == "__main__":
    main()
