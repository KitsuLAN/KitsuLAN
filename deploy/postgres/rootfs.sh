#!/bin/sh
# Корень итогового образа (Dockerfile): Postgres 18 и pg_search с библиотеками — без оболочки и пакетов.
#
#   /rootfs        программы, модули, данные Postgres, их библиотеки, locale-archive, passwd и group — root
#   /rootfs-owned  пустой кластер-заготовка, каталоги данных и сокета — владелец uid 70
#
# Библиотеки — по ldd программ и модулей; не найденная библиотека валит сборку. glibc, libgcc и libstdc++ не
# переносятся: они в distroless cc той же Debian 13. `/lib` там — ссылка на `/usr/lib`: пути — через `/usr/lib`.
set -eu
out=$1
owned=/rootfs-owned
pg=/usr/lib/postgresql/18

mkdir -p "$out$pg/bin" "$out/usr/share/postgresql" "$out/usr/lib/locale" "$out/etc"

# Программы: сервер, проверка готовности, обслуживание (psql, pg_dump и pg_restore — update.sh и стенды).
for p in postgres pg_isready psql pg_dump pg_restore pg_controldata pg_resetwal pg_amcheck; do
  cp -a "$pg/bin/$p" "$out$pg/bin/"
done
# Модули — все, кроме JIT на LLVM (≈100 МБ; сервер работает с jit = off).
cp -a "$pg/lib" "$out$pg/"
rm -rf "$out$pg/lib/llvmjit"* "$out$pg/lib/bitcode"
cp -a /usr/share/postgresql/18 "$out/usr/share/postgresql/"
# Локали: C.utf8 — для новых кластеров (lc_messages и прочие), en_US.utf8 в locale-archive — для прежних томов
# (Alpine): без неё сервер их не откроет.
cp -a /usr/lib/locale/C.utf8 /usr/lib/locale/locale-archive "$out/usr/lib/locale/"

missing=$(for f in "$out$pg"/bin/* $(find "$out$pg/lib" -name '*.so'); do ldd "$f"; done | grep 'not found' || true)
if [ -n "$missing" ]; then
  echo "rootfs: не найдены библиотеки:" >&2
  echo "$missing" | sort -u >&2
  exit 1
fi
for f in "$out$pg"/bin/* $(find "$out$pg/lib" -name '*.so'); do ldd "$f"; done |
  awk '$2 == "=>" && $3 ~ /^\// { print $3 }' | sort -u |
  grep -Ev '/(libc|libm|libpthread|libdl|librt|libgcc_s|libstdc\+\+|ld-linux[^/]*)\.so' |
  sed 's|^/lib/|/usr/lib/|' | sort -u |
  while read -r lib; do cp -L --parents "$lib" "$out"; done

cat > "$out/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/sbin/nologin
nobody:x:65534:65534:nobody:/nonexistent:/sbin/nologin
postgres:x:70:70:PostgreSQL:/var/lib/postgresql:/sbin/nologin
EOF
cat > "$out/etc/group" <<'EOF'
root:x:0:
nobody:x:65534:
postgres:x:70:
EOF

# Кластер-заготовка: initdb один раз здесь, где есть /bin/sh. Суперпользователь — postgres без пароля (только
# локально); пользователя (без суперправ) и базу из POSTGRES_USER и POSTGRES_DB создаёт запускатель.
# Расширения — в template1 (Р311): vector создаёт только суперпользователь, а новые базы — и базу ядра, и
# базу проверки восстановления — Postgres копирует из template1 вместе с ними.
template="$owned/usr/share/kitsulan-postgres/template"
mkdir -p "$(dirname "$template")" "$owned/var/lib/postgresql" "$owned/var/run/postgresql"
chown -R postgres:postgres "$owned"
su postgres -s /bin/sh -c "initdb --pgdata='$template' --username=postgres --encoding=UTF8 \
  --locale-provider=builtin --builtin-locale=C.UTF-8 --locale=C.UTF-8 \
  --auth-local=trust --auth-host=scram-sha-256 --no-instructions" >/dev/null
cat >> "$template/postgresql.conf" <<'EOF'

# kitsulan-postgres
listen_addresses = '*'
unix_socket_directories = '/var/run/postgresql'
EOF
echo 'host all all all scram-sha-256' >> "$template/pg_hba.conf"

log=$(echo 'CREATE EXTENSION pg_search CASCADE' |
  su postgres -s /bin/sh -c "postgres --single -D '$template' -c shared_preload_libraries=pg_search template1" 2>&1 >/dev/null)
if echo "$log" | grep -qE 'ERROR|FATAL'; then
  echo "rootfs: расширения в template1 не созданы:" >&2
  echo "$log" >&2
  exit 1
fi
