#!/usr/bin/env bash
# Данные для замеров клиента на стенде fresh: учётка `bench`, большое сообщество (1000 участников,
# 30 ролей, 50 каналов, 10 000 сообщений в #общий), 14 малых и 30 личных каналов. Что и как
# создаётся — в шапке seed.exs: всё функциями ядра в работающем узле, без записи в таблицы.
#
#   tools/client-bench/seed.sh                         # стенд fresh
#   KITSULAN_CORE_CONTAINER=… tools/client-bench/seed.sh  # другой контейнер ядра
#
# Пароль `bench` — случайный; в контейнер идёт переменной окружения (не аргументом), в вывод не
# попадает. Если `bench` создан этим запуском, пароль дописывается в services/core/tmp/test-accounts.md.
# Повторный запуск пропускает созданное и досылает недостающее; пароль у `bench` остаётся прежним.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
container=${KITSULAN_CORE_CONTAINER:-kitsulan-fresh-core-1}
accounts="$root/services/core/tmp/test-accounts.md"
remote=/tmp/client-bench-seed.exs

if ! docker exec "$container" true 2>/dev/null; then
  echo "контейнер $container не запущен" >&2
  exit 1
fi

# 20 знаков a–z0–9 группами по 4: ~103 бита.
raw=""
while [ ${#raw} -lt 20 ]; do
  raw="$raw$(openssl rand -base64 48 | LC_ALL=C tr -dc 'a-z0-9')"
done
KITSULAN_BENCH_PASSWORD="${raw:0:4}-${raw:4:4}-${raw:8:4}-${raw:12:4}-${raw:16:4}"
export KITSULAN_BENCH_PASSWORD
unset raw

docker cp "$here/seed.exs" "$container:$remote" >/dev/null

started=$(date +%s)
status=0
# `-e ИМЯ` без значения: docker берёт переменную из своего окружения. Вывод — и на экран, и в
# переменную: по строке BENCH_ACCOUNT видно, создан ли bench.
output=$(docker exec -e KITSULAN_BENCH_PASSWORD "$container" \
  bin/kitsulan rpc "Code.eval_file(\"$remote\")" 2>&1 | tee /dev/stderr) || status=$?

if grep -q '^BENCH_ACCOUNT: created' <<<"$output"; then
  if ! grep -q 'tools/client-bench/seed.sh' "$accounts" 2>/dev/null; then
    printf '\n## Замеры клиента на `kitsulan-fresh` (tools/client-bench/seed.sh)\n\n' >>"$accounts"
  fi
  printf -- '- bench (Замеры; владелец «Большой норы» и семи малых сообществ, участник ещё семи; создан %s): пароль `%s`\n' \
    "$(date +%d.%m)" "$KITSULAN_BENCH_PASSWORD" >>"$accounts"
  echo "пароль bench записан в services/core/tmp/test-accounts.md" >&2
elif grep -q '^BENCH_ACCOUNT: exists' <<<"$output" && ! grep -q '^- bench ' "$accounts" 2>/dev/null; then
  echo "bench уже был, но в test-accounts.md его нет — пароль неизвестен;" \
    "сбросьте доступ: docker exec $container bin/kitsulan-admin reset-access bench" >&2
fi

unset KITSULAN_BENCH_PASSWORD
echo "сидер шёл $(($(date +%s) - started)) с, код выхода $status" >&2
exit "$status"
