# Край KitsuLAN (Ш7б, docs/REVIEW_voice.md § 12): Angie на 80 и 443 — HTTPS, HTTP/3, TURN/TLS по SNI.
# Режим сертификата и конфиг выбирает `kitsulan-edge` при запуске.
FROM docker.angie.software/angie:1.12.6-minimal

# openssl — свой сертификат без домена (Р255).
RUN apk add --no-cache openssl

COPY kitsulan-edge.sh /usr/local/bin/kitsulan-edge
COPY angie.conf.in /etc/kitsulan-edge/angie.conf.in
COPY voice-node.conf.in /etc/kitsulan-edge/voice-node.conf.in

EXPOSE 80/tcp 443/tcp 443/udp
ENTRYPOINT ["/bin/sh", "/usr/local/bin/kitsulan-edge"]
