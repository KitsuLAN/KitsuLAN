# Postgres 18 с pg_search (Р310) без оболочки и пакетного менеджера: distroless поверх glibc Debian 13.
#
# Сборочный слой — официальный postgres:18.7-trixie и пакет pg_search; в итоговый образ переносятся только
# программы, модули и данные Postgres с их библиотеками (rootfs.sh). Первый запуск делает свой запускатель
# (launcher/): initdb без /bin/sh не работает, поэтому пустой кластер собирается здесь, а запускатель копирует
# его в пустой том, задаёт пароль и создаёт базу. Сервер — uid 70, как в образе Alpine: прежние тома
# открываются без chown.

FROM rust:1.99.1-slim-trixie@sha256:f6c4a35d21dbb3c89d7a8d056c193e94fc09037f2b58dd858b09c39a47dd02d7 AS launcher
WORKDIR /src
COPY launcher/ .
RUN cargo test --release --locked && cargo build --release --locked && strip target/release/kitsulan-postgres

# Пакет pg_search под архитектуру сборки, с проверкой sha256 (релиз ParadeDB v0.26.8).
FROM postgres:18.7-trixie@sha256:64c8b0d31e4ab6ea665e8426ea406a94bf52de3c05b3a4a8bf713704eefa9328 AS pg-amd64
ADD --checksum=sha256:fce8ac061d08360bf67dc5203c22db4b8f2bd8ef26547fc2fcf5d284ec4b837b \
    https://github.com/paradedb/paradedb/releases/download/v0.26.8/postgresql-18-pg-search_0.26.8-1PARADEDB-trixie_amd64.deb \
    /tmp/pg_search.deb

FROM postgres:18.7-trixie@sha256:64c8b0d31e4ab6ea665e8426ea406a94bf52de3c05b3a4a8bf713704eefa9328 AS pg-arm64
ADD --checksum=sha256:0717222215358824697fa9bb292758ea15999e3100b67a31a0bd206e78aee9a8 \
    https://github.com/paradedb/paradedb/releases/download/v0.26.8/postgresql-18-pg-search_0.26.8-1PARADEDB-trixie_arm64.deb \
    /tmp/pg_search.deb

# pg_search требует расширение vector (`requires` в его control), а пакет его не тянет: pgvector — из PGDG,
# откуда и сам Postgres образа.
FROM pg-${TARGETARCH} AS pg
# pg_search.so приходит с отладочными символами (≈260 МБ из ≈340): strip оставляет динамические.
RUN apt-get update \
 && apt-get install -y --no-install-recommends postgresql-18-pgvector /tmp/pg_search.deb binutils \
 && strip --strip-unneeded /usr/lib/postgresql/18/lib/pg_search.so \
 && rm -rf /var/lib/apt/lists/* /tmp/pg_search.deb
COPY rootfs.sh /rootfs.sh
RUN sh /rootfs.sh /rootfs

FROM gcr.io/distroless/cc-debian13:nonroot@sha256:147226966a55b5d45e282d5c504872f2b0abcc2ef2a3a7eba44f8e175f872bdd
COPY --from=pg /rootfs/ /
COPY --from=pg --chown=70:70 /rootfs-owned/ /
COPY --from=launcher /src/target/release/kitsulan-postgres /usr/local/bin/kitsulan-postgres
ENV PATH=/usr/lib/postgresql/18/bin:/usr/local/bin:/usr/bin:/bin \
    PGDATA=/var/lib/postgresql/18/docker
USER 70:70
VOLUME /var/lib/postgresql
EXPOSE 5432
STOPSIGNAL SIGINT
ENTRYPOINT ["/usr/local/bin/kitsulan-postgres"]
# pg_search работает только загруженным при старте; аргументы запускатель передаёт postgres — и новым
# кластерам, и прежним томам.
CMD ["-c", "shared_preload_libraries=pg_search"]
