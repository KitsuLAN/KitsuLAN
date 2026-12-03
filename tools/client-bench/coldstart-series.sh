#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Серия запусков KitsuLAN.app и Discord для бюджета клиента (§ 8.1 плана, Р333): каждое приложение
# закрывается, через 5 с запускается заново (`coldstart.py`: кадры экрана 15 с), `runs` раз подряд.
# Запускать из терминала с разрешением «Запись экрана» (Системные настройки → Конфиденциальность).
# Кэш диска после первого закрытия тёплый у обоих приложений одинаково.
#
#   sh tools/client-bench/coldstart-series.sh <новый каталог> [runs]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$1
runs=${2:-3}
kitsulan="$here/../../clients/target/release/bundle/macos/KitsuLAN.app"

mkdir "$out"
for spec in "kitsulan|$kitsulan|KitsuLAN.app/Contents/MacOS/kitsulan-tauri" \
	"discord|/Applications/Discord.app|Discord.app/Contents/MacOS/Discord"; do
	name=${spec%%|*}
	rest=${spec#*|}
	app=${rest%%|*}
	process=${rest#*|}
	i=1
	while [ "$i" -le "$runs" ]; do
		pkill -f "$process" || true
		while pgrep -f "$process" >/dev/null; do sleep 0.5; done
		sleep 5
		python3 -I "$here/coldstart.py" --app "$app" --out "$out/$name-$i" --seconds 15
		i=$((i + 1))
	done
done
echo "готово: $out"
