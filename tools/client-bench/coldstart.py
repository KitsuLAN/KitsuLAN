#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Холодный старт приложения на macOS — для бюджета клиента (§ 8.1 плана, Р333).

Запускает приложение (`open`) и снимает экран примерно раз в 100–200 мс, `--seconds` секунд: кадр
`<мс от запуска>.jpg` в `--out`. Момент «канал на экране» ищется по кадрам — одним способом для
KitsuLAN.app и Discord. Приложение перед запуском должно быть закрыто. Терминалу нужно разрешение
«Запись экрана», иначе на кадрах — только рабочий стол.

    python3 -I tools/client-bench/coldstart.py --app /Applications/Discord.app --out <каталог>
"""

import argparse
import os
import subprocess
import sys
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", required=True, help="путь к .app")
    parser.add_argument("--out", required=True, help="каталог для кадров (новый)")
    parser.add_argument("--seconds", type=float, default=20)
    parser.add_argument("--env", action="append", default=[], help="VAR=значение для приложения")
    args = parser.parse_args()

    executable = os.path.join(args.app, "Contents", "MacOS")
    running = subprocess.run(["pgrep", "-f", executable], capture_output=True, text=True).stdout.strip()
    if running:
        sys.exit(f"приложение уже запущено ({running.split()[0]}): закройте его")
    os.makedirs(args.out, exist_ok=False)

    command = ["open", "-n", args.app]
    for pair in args.env:
        command[1:1] = ["--env", pair]
    started = time.monotonic()
    subprocess.run(command, check=True)
    frames = 0
    while time.monotonic() - started < args.seconds:
        at = int((time.monotonic() - started) * 1000)
        subprocess.run(["screencapture", "-x", "-m", "-t", "jpg", os.path.join(args.out, f"{at:06d}.jpg")])
        frames += 1
    print(f"кадров: {frames} за {args.seconds} с → {args.out}")


if __name__ == "__main__":
    main()
