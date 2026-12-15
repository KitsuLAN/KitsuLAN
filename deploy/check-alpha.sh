#!/bin/sh
# Проверяем эффективные значения Compose до сборки и запуска. Не выводим окружение.
set -eu
cd "$(dirname "$0")/.."
docker compose -f deploy/compose.yaml config -q
docker compose -f deploy/compose.yaml config --environment | awk -F= '
  function reject(key) { print "Недопустимая настройка " key > "/dev/stderr"; failed=1 }
  /^KITSULAN_(DB_PASSWORD|DB_APP_PASSWORD|CLUSTER_COOKIE|HOST|VOICE_NODE_IP|PRIVACY|ADMIN_ALLOW|FRONT_PROXIES)=/ {
    env[$1]=substr($0, length($1)+2)
  }
  END {
    split("KITSULAN_DB_PASSWORD KITSULAN_DB_APP_PASSWORD KITSULAN_CLUSTER_COOKIE", keys, " ")
    for (i in keys) {
      key=keys[i]
      if (length(env[key]) != 48 || env[key] !~ /^[0-9a-fA-F]+$/ || seen[env[key]]++) reject(key)
    }
    if (env["KITSULAN_HOST"] !~ /^[a-zA-Z0-9._-]+$/) reject("KITSULAN_HOST")
    if (env["KITSULAN_VOICE_NODE_IP"] !~ /^[0-9A-Fa-f:.]+$/) reject("KITSULAN_VOICE_NODE_IP")
    if (length(env["KITSULAN_PRIVACY"]) && env["KITSULAN_PRIVACY"] !~ /^(development|standard|strict)$/) reject("KITSULAN_PRIVACY")
    for (key in env) {
      if (key !~ /_(ADMIN_ALLOW|FRONT_PROXIES)$/ || !length(env[key])) continue
      n=split(env[key], nets, ",")
      for (i=1; i<=n; ++i) {
        if (nets[i] !~ /^[0-9a-fA-F:.]+(\/[1-9][0-9]*)?$/ || nets[i] !~ /[.:]/) reject(key)
        if (key == "KITSULAN_FRONT_PROXIES" && nets[i] ~ /\//) reject(key)
      }
    }
    exit failed
  }'
