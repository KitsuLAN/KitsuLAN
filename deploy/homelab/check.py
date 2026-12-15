"""Проверка А5 с клиентской машины в LAN и WAN, без аккаунта и токенов."""
import argparse
import base64
import http.client
import json
import secrets
import socket
import ssl
import struct
import subprocess
import sys
from urllib.parse import urlsplit


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def stun(sock, tls):
    # TURN Allocate с REQUESTED-TRANSPORT=UDP. Без учётных данных
    # ожидается 401 с nonce. Для STUN Binding достаточно успешного ответа.
    transaction = secrets.token_bytes(12)
    body = struct.pack("!HHI", 25, 4, 17 << 24) if tls else b""
    sock.sendall(struct.pack("!HHI12s", 3 if tls else 1, len(body), 0x2112A442, transaction) + body)
    if tls:
        with sock.makefile("rb") as stream:
            header = stream.read(20)
            data = stream.read(int.from_bytes(header[2:4], "big"))
    else:
        response = sock.recv(65535)
        header, data = response[:20], response[20:]
    require(len(header) == 20, "Нет ответа STUN")
    kind, length, cookie, received = struct.unpack("!HHI12s", header)
    require(cookie == 0x2112A442 and received == transaction and length == len(data), "Неверный ответ STUN")
    attrs = {}
    while data:
        require(len(data) >= 4, "Обрезан заголовок STUN")
        attr, size = struct.unpack("!HH", data[:4])
        require(len(data) >= 4 + size, "Обрезан атрибут STUN")
        attrs[attr] = data[4:4 + size]
        data = data[4 + ((size + 3) & ~3):]
    if tls:
        require(kind == 0x113 and attrs.get(9, b"")[2:4] == bytes([4, 1]) and 21 in attrs,
                "Нет запроса авторизации TURN")
    else:
        require(kind == 0x101 and (32 in attrs or 1 in attrs), "Нет адреса в ответе STUN")


def check(site, turn, media, context, http3):
    for host in dict.fromkeys((site, turn, media)):
        addresses = socket.getaddrinfo(host, None)
        print(host, *sorted({r[4][0] for r in addresses}))

    def get(path, expected, headers=None, secure=True):
        conn = (http.client.HTTPSConnection(site, timeout=8, context=context) if secure
                else http.client.HTTPConnection(site, timeout=8))
        try:
            conn.request("GET", path, headers=headers or {})
            response = conn.getresponse()
            require(response.status == expected, f"{path} HTTP {response.status}, ожидался {expected}")
            if not secure:
                redirect = urlsplit(response.getheader("Location", ""))
                require(redirect.scheme == "https" and redirect.netloc == site and redirect.path == path,
                        "Неверное перенаправление на HTTPS")
            return response.read(65536)
        finally:
            conn.close()

    get("/", 301, secure=False)
    get("/", 200)
    health = json.loads(get("/health", 200))
    build = json.loads(get("/kitsulan-build.json", 200))
    require(health.get("status") == "ok" and health.get("commit") == build["build"], "Проверьте версии")
    get("/readyz", 404)
    get("/gateway", 101, {"Upgrade": "websocket", "Connection": "Upgrade",
                          "Sec-WebSocket-Version": "13",
                          "Sec-WebSocket-Key": base64.b64encode(secrets.token_bytes(16)).decode()})
    print("HTTPS, клиент, Gateway OK", build["build"])
    with socket.create_connection((turn, 443), timeout=8) as tcp:
        with context.wrap_socket(tcp, server_hostname=turn) as tls:
            stun(tls, True)
    print("TURN/TLS 443 OK")
    with socket.create_connection((media, 7881), timeout=8):
        print("Соединение с 7881/TCP OK")
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
        udp.settimeout(8)
        udp.connect((media, 3478))
        stun(udp, False)
    print("STUN 3478/UDP OK")
    if http3:
        subprocess.run(["curl", "--http3-only", "--noproxy", "*", "-fsS", "--max-time", "10",
                        "-o", "/dev/null", f"https://{site}/health"], check=True)
        print("HTTP/3 OK")
    print("Медиапоток 7882/UDP и ретрансляцию проверяйте в звонке.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("site")
    parser.add_argument("turn")
    parser.add_argument("--media", help="IP или имя узла LiveKit, по умолчанию имя сайта")
    parser.add_argument("--http3", action="store_true", help="дополнительно проверить curl с HTTP/3")
    args = parser.parse_args()
    try:
        check(args.site, args.turn, args.media or args.site, ssl.create_default_context(), args.http3)
    except (OSError, ValueError, KeyError, http.client.HTTPException, subprocess.CalledProcessError) as error:
        sys.exit(f"А5 — {error}")
