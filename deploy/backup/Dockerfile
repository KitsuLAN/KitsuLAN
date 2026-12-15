# Бэкап сервера KitsuLAN через restic (Ш6ж, Р239, Р250–Р253): Postgres, ключ сервера и данные
# Kitsunebi — в зашифрованный репозиторий restic; хранилище — любое, что умеет restic или rclone.
# pg_dump — той же версии, что Postgres сервера (18).

FROM docker.io/postgres:18-alpine

RUN apk add --no-cache restic rclone sqlite tini
COPY backup.sh schedule.sh restore.sh restore-check.sh mirror-restore.sh common.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/backup.sh /usr/local/bin/schedule.sh /usr/local/bin/restore.sh \
  /usr/local/bin/restore-check.sh /usr/local/bin/mirror-restore.sh

# Остановка при обновлении должна прерывать и дочерний sleep расписания.
ENTRYPOINT ["/sbin/tini", "-g", "--"]
CMD ["schedule.sh"]
