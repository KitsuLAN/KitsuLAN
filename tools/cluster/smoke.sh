#!/usr/bin/env bash
# Проверка кластера ядра на стенде (Р342, Р343): копии ядра проекта Compose или релиза Helm — состав,
# лидер, номера Snowflake, владелец сообщества, переезд места при остановке и возвращении копии, общий
# защитный предел.
#
#   tools/cluster/smoke.sh                                         # проект Compose kitsulan-fresh
#   KITSULAN_PROJECT=kitsulan tools/cluster/smoke.sh                # другой проект Compose
#   KITSULAN_NAMESPACE=kitsulan KITSULAN_RELEASE=kitsulan tools/cluster/smoke.sh   # Kubernetes (Р344)
#
# Compose: останавливает на время одну копию (`docker stop`) и запускает её снова (`docker start`).
# Kubernetes: удаляет под копии — Deployment поднимает новый, с новым адресом. Ничего больше не удаляет и
# не пишет в базу, кроме обычной работы ядра. Resume на другом узле так не проверить — нужен клиент
# шлюза (deploy/README.md, «Кластер ядра»).
set -euo pipefail

project=${KITSULAN_PROJECT:-kitsulan-fresh}
namespace=${KITSULAN_NAMESPACE:-}
release=${KITSULAN_RELEASE:-kitsulan}
failed=0

ok() { printf 'ок     %s\n' "$*"; }
fail() { printf 'ОШИБКА %s\n' "$*"; failed=1; }

kc() { kubectl -n "$namespace" "$@"; }

rpc() {
  if [ -n "$namespace" ]; then
    kc exec "$1" -c core -- /app/bin/kitsulan rpc "$2" 2>/dev/null
  else
    docker exec "$1" /app/bin/kitsulan rpc "$2" 2>/dev/null
  fi
}

containers() {
  if [ -n "$namespace" ]; then
    kc get pods -l "app.kubernetes.io/instance=$release,app.kubernetes.io/component=core" \
      --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' | sort
  else
    docker ps --filter "label=com.docker.compose.project=$project" \
      --filter "label=com.docker.compose.service=core" --format '{{.Names}}' | sort
  fi
}

wait_healthy() {
  for _ in $(seq 1 60); do
    [ "$(docker inspect -f '{{.State.Health.Status}}' "$1")" = healthy ] && return 0
    sleep 2
  done
  return 1
}

stop_copy() {
  if [ -n "$namespace" ]; then kc delete pod "$1" --wait=true >/dev/null; else docker stop "$1" >/dev/null; fi
}

# Копия снова в строю: в Compose — та же, в Kubernetes — новый под вместо удалённого (имя — в $returned).
start_copy() {
  returned=""
  if [ -z "$namespace" ]; then
    docker start "$1" >/dev/null
    wait_healthy "$1" && returned=$1
    return
  fi
  for _ in $(seq 1 60); do
    returned=$(comm -13 <(printf '%s\n' "${cores[@]}" | sort) <(containers) | head -n 1)
    if [ -n "$returned" ] && kc wait --for=condition=Ready "pod/$returned" --timeout=120s >/dev/null 2>&1; then
      return
    fi
    sleep 2
  done
  returned=""
}

cores=()
while IFS= read -r line; do cores+=("$line"); done < <(containers)
count=${#cores[@]}
where_from=${namespace:+релиз $release в $namespace}
where_from=${where_from:-проект $project}
if [ "$count" -lt 2 ]; then
  echo "smoke.sh: $where_from — копий ядра $count; нужен кластер (deploy/compose.cluster.yaml, core.replicas)" >&2
  exit 1
fi
echo "$where_from: копий ядра $count"

# --- Состав, лидер, номера Snowflake ---
leaders=""
snowflakes=""
for c in "${cores[@]}"; do
  line=$(rpc "$c" 'IO.write("#{length(Kitsulan.Cluster.members())} #{Kitsulan.Cluster.leader()} #{Kitsulan.Snowflake.node_id()} #{node()}")')
  read -r members leader snowflake name <<<"$line"
  [ "$members" = "$count" ] && ok "$c ($name): узлов в составе $members" || fail "$c: узлов в составе $members, копий $count"
  leaders="$leaders $leader"
  snowflakes="$snowflakes $snowflake"
done
[ "$(echo $leaders | tr ' ' '\n' | sort -u | wc -l | tr -d ' ')" = 1 ] && ok "лидер у всех один:$(echo $leaders | cut -d' ' -f1)" || fail "лидеры расходятся:$leaders"
[ "$(echo $snowflakes | tr ' ' '\n' | sort -u | wc -l | tr -d ' ')" = "$count" ] && ok "номера Snowflake разные:$snowflakes" || fail "номера Snowflake повторяются:$snowflakes"

# --- Владелец сообщества ---
first=${cores[0]}
guild=$(rpc "$first" 'import Ecto.Query; IO.write(Kitsulan.Repo.one(from g in "guilds", where: is_nil(g.deleted_at), select: min(g.id)) || 0)')
if [ "$guild" = 0 ]; then
  fail "в базе нет сообществ — проверка владельца пропущена"
else
  owner=$(rpc "$first" "IO.write(Kitsulan.Cluster.owner({:guild, $guild}))")
  rpc "$first" "{:ok, _} = Kitsulan.Guilds.state($guild); IO.write(:ok)" >/dev/null
  where=""
  owner_container=""
  for c in "${cores[@]}"; do
    here=$(rpc "$c" "IO.write(\"#{node()} #{Registry.lookup(Kitsulan.Guilds.Registry, $guild) != []}\")")
    read -r name present <<<"$here"
    [ "$present" = true ] && where="$where $name"
    [ "$name" = "$owner" ] && owner_container=$c
  done
  [ "$where" = " $owner" ] && ok "сообщество $guild — только у владельца $owner" || fail "сообщество $guild живёт на:$where, владелец $owner"

  # --- Переезд при остановке и возвращении копии ---
  other=$(printf '%s\n' "${cores[@]}" | grep -vx "$owner_container" | head -n 1)
  stop_copy "$owner_container"
  sleep 3
  new_owner=$(rpc "$other" "IO.write(Kitsulan.Cluster.owner({:guild, $guild}))")
  rpc "$other" "{:ok, _} = Kitsulan.Guilds.state($guild); IO.write(:ok)" >/dev/null
  moved=$(rpc "$other" "IO.write(:erpc.call(Kitsulan.Cluster.owner({:guild, $guild}), Registry, :lookup, [Kitsulan.Guilds.Registry, $guild]) != [])")
  [ "$new_owner" != "$owner" ] && [ "$moved" = true ] && ok "владелец остановлен — сообщество у $new_owner" || fail "после остановки владельца: владелец $new_owner, процесс $moved"

  start_copy "$owner_container"
  if [ -n "$returned" ]; then
    sleep 3
    back=$(rpc "$returned" "IO.write(\"#{Kitsulan.Cluster.owner({:guild, $guild})} #{node()}\")")
    read -r back_owner back_name <<<"$back"
    rpc "$other" "{:ok, _} = Kitsulan.Guilds.state($guild); IO.write(:ok)" >/dev/null
    home=$(rpc "$returned" "IO.write(Registry.lookup(Kitsulan.Guilds.Registry, $guild) != [])")
    stale=$(rpc "$other" "IO.write(Registry.lookup(Kitsulan.Guilds.Registry, $guild) != [])")
    if [ "$back_owner" = "$back_name" ] && [ "$home" = true ] && [ "$stale" = false ]; then
      ok "копия вернулась ($back_name) — сообщество снова у неё, у прежнего временного владельца его нет"
    elif [ "$back_owner" != "$back_name" ]; then
      ok "копия вернулась ($back_name), владелец сообщества теперь $back_owner (адрес копии сменился)"
    else
      fail "после возвращения: владелец $back_owner, у копии $home, у другой $stale"
    fi
  else
    fail "$owner_container: копия не вернулась в строй"
  fi
fi

# --- Общий защитный предел ---
key="smoke-$(date +%s)-$$"
results=""
cores=()
while IFS= read -r line; do cores+=("$line"); done < <(containers)
for i in 0 1 2; do
  c=${cores[$((i % count))]}
  r=$(rpc "$c" "IO.write(inspect(Kitsulan.RateLimit.hit_shared({:smoke, \"$key\"}, 2, 60_000)))")
  results="$results $r"
done
case "$results" in
  *"{:error,"*) ok "защитный предел общий: третья попытка с другой копии — отказ ($results )" ;;
  *) fail "защитный предел не общий:$results" ;;
esac

[ "$failed" = 0 ] && echo "кластер в порядке" || { echo "есть ошибки"; exit 1; }
