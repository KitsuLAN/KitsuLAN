#!/bin/sh
# Бэкап по расписанию (Р251): раз в BACKUP_INTERVAL_HOURS часов (24), первый — через
# BACKUP_FIRST_DELAY_MINUTES минут после старта (5), пока поднимаются ядро и узел. Неудача не
# останавливает расписание: следующий бэкап — в свой срок.
set -u
. /usr/local/bin/common.sh
require_repository
password

# Ядро видит, что бэкап включён и по какому расписанию (Р297).
status_write schedule started

# tini -g передаёт TERM также дочерним процессам. Во время сна
# завершаемся штатно, во время копирования оставляем обработчик backup.sh.
pause_schedule() {
  trap 'exit 0' TERM INT
  sleep "$1" &
  wait "$!"
  trap - TERM INT
}

pause_schedule "$(( ${BACKUP_FIRST_DELAY_MINUTES:-5} * 60 ))"
while true; do
  if backup.sh; then
    echo "бэкап: следующий через ${BACKUP_INTERVAL_HOURS:-24} ч"
  else
    echo "бэкап: не удался (код $?) — следующая попытка в свой срок" >&2
  fi
  pause_schedule "$(( ${BACKUP_INTERVAL_HOURS:-24} * 3600 ))"
done
