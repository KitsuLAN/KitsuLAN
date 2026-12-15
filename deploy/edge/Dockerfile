# Край KitsuLAN (Ш7б, docs/REVIEW_voice.md § 12): Angie на 80 и 443 — HTTPS, HTTP/3, TURN/TLS по SNI; в
# Kubernetes — маршрутизатор без TLS за Ingress (Р344). Режим и конфиг выбирает `kitsulan-edge` при запуске.
ARG ANGIE_VERSION=1.12.6
FROM docker.angie.software/angie:${ANGIE_VERSION}-minimal@sha256:e6a619bb94270bd5467303d2455d3873926287fa01935aa0e62bfc9ebd1862d4
ARG ANGIE_VERSION

# openssl — свой сертификат без домена (Р255). Модуль brotli — готовые копии `.br` веб-клиента
# (`brotli_static`); его версия — та же, что у Angie: другую Angie не загрузит, а apk ради неё обновил бы
# сам Angie.
RUN apk add --no-cache openssl "angie-module-brotli=${ANGIE_VERSION}-r0"

COPY kitsulan-edge.sh /usr/local/bin/kitsulan-edge
COPY angie.conf.in router.conf.in routes.conf.in voice-node.conf.in /etc/kitsulan-edge/

# 8080 — маршрутизатор за Ingress (KITSULAN_TLS=off, Р344).
EXPOSE 80/tcp 443/tcp 443/udp 8080/tcp
ENTRYPOINT ["/bin/sh", "/usr/local/bin/kitsulan-edge"]
