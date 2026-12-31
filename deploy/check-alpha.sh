#!/bin/sh
# Проверяем эффективные значения Compose до сборки и запуска. Не выводим окружение.
set -eu
cd "$(dirname "$0")/.."
docker compose -f deploy/compose.yaml config -q
docker compose -f deploy/compose.yaml config --environment | awk -F= '
  function reject(key) { print "Недопустимая настройка " key > "/dev/stderr"; failed=1 }
  /^KITSULAN_GROUP_DM_LIMIT=/ && ($2 !~ /^[0-9]+$/ || $2 < 3 || $2 > 50) { reject($1) }
  /^KITSULAN_KND1=/ && (NF != 2 || $2 !~ /^(on|off)$/) { reject($1) }
  /^KITSUNEBI_UPDATE_BASES=/ && (NF != 2 || $2 !~ /^[1-8]$/) { reject($1) }
  /^KITSUNEBI_UPDATE_EVICT=/ && (NF != 2 || $2 !~ /^[01]$/) { reject($1) }
  /^KITSUNEBI_UPDATE_BYTES_PER_MS=/ && (NF != 2 || $2 !~ /^[0-9]+$/) { reject($1) }
  /^KITSULAN_MEDIA_FILTER=/ && $2 !~ /^(off|normal|strict)$/ { reject($1) }
  /^KITSULAN_RESOURCE_PROFILE=/ && $2 !~ /^(alpha|standard)$/ { reject($1) }
  /^KITSUNEBI_DISK_RESERVE_BYTES=/ && (NF != 2 || $2 !~ /^[1-9][0-9]*$/) { reject($1) }
  /^KITSULAN_(DB_PASSWORD|DB_APP_PASSWORD|CLUSTER_COOKIE|HOST|TURN_HOST|TLS|EDGE_AUX_PORT|VOICE_NODE_IP|PRIVACY|ADMIN_ALLOW|FRONT_PROXIES)=/ {
    env[$1]=substr($0, length($1)+2)
  }
  function domain(name, labels, i) {
    if (length(name) > 253 || name !~ /[.][a-z]+$/) return 0
    split(name, labels, "[.]")
    for (i in labels) {
      if (length(labels[i]) > 63 || labels[i] !~ /^[a-z0-9-]+$/ || labels[i] ~ /^-|-$/) return 0
    }
    return 1
  }
  END {
    if (env["KITSULAN_TLS"] == "split") {
      proxy=env["KITSULAN_FRONT_PROXIES"]
      if (split(proxy, octets, "[.]") != 4) reject("KITSULAN_FRONT_PROXIES")
      for (i in octets) {
        if (octets[i] !~ /^[0-9]+$/ || octets[i]+0 > 255) reject("KITSULAN_FRONT_PROXIES")
      }
      host=tolower(env["KITSULAN_HOST"])
      turn=tolower(env["KITSULAN_TURN_HOST"])
      if (turn == host || !domain(turn)) reject("KITSULAN_TURN_HOST")
      if (!domain(host)) reject("KITSULAN_HOST")
      if (env["KITSULAN_EDGE_AUX_PORT"] !~ /^([0-9.]+:)?[0-9]+:9443\/tcp$/) reject("KITSULAN_EDGE_AUX_PORT")
    }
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
