# Край KitsuLAN (Ш7б, docs/REVIEW_voice.md § 12): Angie на 80 и 443 — HTTPS, HTTP/3, TURN/TLS по SNI; в
# Kubernetes — маршрутизатор без TLS за Ingress (Р344). Режим и конфиг выбирает `kitsulan-edge` при запуске.
FROM docker.angie.software/angie:1.12.6-minimal

# openssl — свой сертификат без домена (Р255).
RUN apk add --no-cache openssl

COPY kitsulan-edge.sh /usr/local/bin/kitsulan-edge
COPY angie.conf.in router.conf.in routes.conf.in voice-node.conf.in /etc/kitsulan-edge/

# 8080 — маршрутизатор за Ingress (KITSULAN_TLS=off, Р344).
EXPOSE 80/tcp 443/tcp 443/udp 8080/tcp
ENTRYPOINT ["/bin/sh", "/usr/local/bin/kitsulan-edge"]
