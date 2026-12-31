# Образ ядра KitsuLAN. Контекст сборки — корень репозитория: ядро зависит от
# packages/proto_ex по относительному пути, поэтому внутри образа сохраняется
# раскладка репозитория (/src/services/core, /src/packages/proto_ex).
#
#   docker compose -f deploy/compose.yaml build     или    deploy/build.sh
#
# Что попадает в контекст — services/core/Dockerfile.dockerignore.
#
# This file is based on these images:
#
#   - https://hub.docker.com/r/hexpm/elixir/tags - for the builder image
#     E.g.: docker.io/hexpm/elixir:1.20.5-erlang-29.1.2-debian-trixie-20261123-slim
#   - https://hub.docker.com/_/debian/tags?name=trixie-20261123-slim - for the runner image
#     E.g.: docker.io/debian:trixie-20261123-slim
#
# Find builder and runner images on Docker Hub or on Hex's Build Server (Bob).
# We recommend using Bob's Web UI to find recent tags:
#
#   - https://bob.hex.pm/docker?repo=hexpm/elixir&os=debian&sort=elixir_version,erlang_version,os_version
#
# We suggest using the same Debian version for both the builder and runner images.
#
# We suggest Debian/Ubuntu instead of Alpine to avoid production compatibility issues
# (such as DNS resolution failures, and dynamically linked NIFs/precompiled binaries).
#
# For finding packages in Debian, search on https://packages.debian.org/.

ARG ELIXIR_VERSION=1.20.5
ARG OTP_VERSION=29.1.2
ARG DEBIAN_VERSION=trixie-20261123-slim

ARG BUILDER_IMAGE="docker.io/hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}@sha256:eed78763a32f23b30c53ac45f3a8f21a63f7d87924be14e1fdbff6f295b7f327"
ARG RUNNER_IMAGE="docker.io/debian:${DEBIAN_VERSION}@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0"
# Rust для NIF журнала звонков (Ш7д, Р325) и ключа инстанса (Р366): версия — как в
# clients/rust-toolchain.toml, Debian — та же, что у сборщика.
ARG RUST_IMAGE="docker.io/rust:1.98.1-slim-trixie@sha256:4cd829461bd5c4d511c32e269da9cb8929223b666519d8004e35fc8d1d771ab7"

FROM ${RUST_IMAGE} AS rust

FROM ${BUILDER_IMAGE} AS builder

# Rust — из официального образа: Rustler собирает NIF при `mix compile`.
COPY --from=rust /usr/local/rustup /usr/local/rustup
COPY --from=rust /usr/local/cargo /usr/local/cargo
ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH=/usr/local/cargo/bin:$PATH

# install build dependencies
RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential git curl ca-certificates \
  && rm -rf /var/lib/apt/lists/*

# prepare build dir
WORKDIR /src/services/core

# install hex + rebar
RUN mix local.hex --force \
  && mix local.rebar --force

# set build ENV
ENV MIX_ENV="prod"

# install mix dependencies
# Загрузки — зависимости hex.pm и Tailwind — до кода контракта: они зависят только от mix.exs, mix.lock и
# конфигурации, и новый контракт (почти каждый пункт плана) не качает их заново — только компилирует.
COPY packages/proto_ex/mix.exs packages/proto_ex/mix.lock /src/packages/proto_ex/
COPY services/core/mix.exs services/core/mix.lock ./
RUN mix deps.get --only $MIX_ENV
RUN mkdir config

# copy compile-time config files before we compile dependencies
# to ensure any relevant config change will trigger the dependencies
# to be re-compiled.
COPY services/core/config/config.exs services/core/config/${MIX_ENV}.exs config/
# Tailwind для стилей панели администратора (Р298) — отдельная программа под эту платформу.
# Загрузчик Erlang отклоняет цепочку сертификатов GitHub на amd64 и arm64.
# SHA-256 обоих бинарников взяты из GitHub Releases tailwindlabs/tailwindcss v4.3.5.
RUN set -eu; case "$(dpkg --print-architecture)" in \
      amd64) arch=x64; sha=e47695cee3f0d90623a91f3939b08bdee610eb5ad99340adff9d4145b284d6cc ;; \
      arm64) arch=arm64; sha=ffcd0d21dbd7c605dc12743ff0c0b47debc963c86b399674084c1c8f2c96ecad ;; \
      *) arch="" ;; \
    esac; \
    if [ -n "$arch" ]; then \
      target="_build/tailwind-linux-$arch-4.3.5"; \
      mkdir -p _build; \
      curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 -o "$target" \
        "https://github.com/tailwindlabs/tailwindcss/releases/download/v4.3.5/tailwindcss-linux-$arch"; \
      echo "$sha  $target" | sha256sum -c -; \
      chmod 755 "$target"; \
    fi; mix assets.setup

# Код контракта — зависимость по пути: меняется чаще всего, поэтому после загрузок.
COPY packages/proto_ex/lib /src/packages/proto_ex/lib
RUN mix deps.compile

COPY services/core/priv priv
# Эмодзи — заранее сжатыми копиями рядом с SVG: Plug.Static отдаёт `.gz`, если
# клиент его принимает (KitsulanWeb.Endpoint).
RUN find priv/static/emoji -name '*.svg' -exec gzip -9 -k -n {} +

COPY services/core/lib lib

# NIF журнала звонков (Ш7д): его крейт и общий с клиентами крейт — по раскладке репозитория
# (native/kitsulan_e2e_nif зависит от ../../../../clients/e2e). NIF ключа инстанса (Р366) —
# native/kitsulan_instance_nif.
COPY clients/e2e /src/clients/e2e
COPY services/core/native native

# Стили панели администратора (Р298): классы — из её шаблонов в lib/.
COPY services/core/assets assets
RUN mix assets.deploy

# Версия сборки для GET /health (Kitsulan.BuildInfo); передаёт deploy/build.sh.
ARG KITSULAN_BUILD_NUMBER
ARG KITSULAN_COMMIT=unknown
ARG KITSULAN_COMMIT_TIME=unknown
ARG KITSULAN_DIRTY=false
ENV KITSULAN_COMMIT=${KITSULAN_COMMIT} \
    KITSULAN_COMMIT_TIME=${KITSULAN_COMMIT_TIME} \
    KITSULAN_DIRTY=${KITSULAN_DIRTY}

# Compile the release
RUN mix compile

# Changes to config/runtime.exs don't require recompiling the code
COPY services/core/config/runtime.exs config/

COPY services/core/rel rel
RUN mix release

# start a new build stage so that the final image will only contain
# the compiled release and other runtime necessities
FROM ${RUNNER_IMAGE} AS final

RUN apt-get update \
  && apt-get install -y --no-install-recommends libstdc++6 openssl libncurses6 libsctp1 locales ca-certificates curl \
  && rm -rf /var/lib/apt/lists/*

# Set the locale
RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen \
  && locale-gen

ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

WORKDIR "/app"
# /data — каталог данных инстанса (секрет подписи и т. п.), том в Compose.
RUN chown nobody /app \
  && mkdir -p /data /issuer /livekit \
  && chown nobody /data /issuer /livekit

# set runner ENV
ENV MIX_ENV="prod"
# `kitsulan-admin` и `kitsulan` — по имени: docker compose exec core kitsulan-admin help (Ш9а).
ENV PATH="/app/bin:$PATH"

# Only copy the final release from the build stage
COPY --from=builder --chown=nobody:root /src/services/core/_build/${MIX_ENV}/rel/kitsulan ./

USER nobody

# /issuer — общий с Kitsunebi том: ядро кладёт туда iss своего ключа (Ш6а); /livekit — общий
# с LiveKit: файл ключа голоса (Ш7).
VOLUME ["/data", "/issuer", "/livekit"]

# Миграции, затем сервер.
CMD ["/app/bin/start-container"]
