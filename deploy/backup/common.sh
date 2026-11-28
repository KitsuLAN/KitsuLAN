#!/bin/sh
# Общее для бэкапа и восстановления (Ш6ж): репозиторий и пароль.

# Пароль репозитория (Р252): задан — берётся; нет — создаётся один раз и кладётся в том.
# Без пароля бэкапы бесполезны: администратор обязан сохранить копию вне сервера.
password() {
  if [ -n "${RESTIC_PASSWORD:-}" ]; then
    export RESTIC_PASSWORD
    return
  fi
  file="${RESTIC_PASSWORD_FILE:-/secrets/restic-password}"
  if [ ! -s "$file" ]; then
    mkdir -p "$(dirname "$file")"
    umask 077
    head -c 32 /dev/urandom | base64 > "$file"
    echo "================================================================"
    echo " Создан пароль репозитория бэкапа (Р252):"
    echo
    echo "   $(cat "$file")"
    echo
    echo " Сохраните его ВНЕ сервера: без него бэкапы не прочитать."
    echo " Он лежит в томе backup-secrets: $file"
    echo "================================================================"
  fi
  export RESTIC_PASSWORD_FILE="$file"
}

require_repository() {
  if [ -z "${RESTIC_REPOSITORY:-}" ]; then
    echo "бэкап: RESTIC_REPOSITORY не задан — куда класть снимки (sftp:…, rest:…, s3:…, rclone:…, /путь)" >&2
    exit 2
  fi
  export RESTIC_REPOSITORY
}
