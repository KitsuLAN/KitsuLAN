"""Приёмка А1 на отдельной копии репозитория без deploy/.env. Нужны Python 3 и protoc."""
import json
import os
from pathlib import Path
import re
import secrets
import ssl
import subprocess as sp
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import HTTPSHandler, ProxyHandler, Request, build_opener

ORIGIN = "https://localhost:28443"
COMPOSE = ["docker", "compose", "-f", "deploy/compose.yaml"]
INSTALL = ["deploy/install.sh", "localhost", "127.0.0.1"]
# Одноразовый локальный стенд с собственным сертификатом, без системных прокси.
client = build_opener(ProxyHandler({}), HTTPSHandler(context=ssl._create_unverified_context()))


def request(path, data=None, token=None, method=None):
    if path.startswith("/"):
        path = ORIGIN + path
    if not path.startswith(ORIGIN + "/"):
        raise ValueError("Ожидался адрес тестового стенда")
    headers = {"Content-Type": "application/proto" if "/rpc/" in path else "text/plain"}
    if token:
        headers["Authorization"] = "Bearer " + token
    with client.open(Request(path, data, headers, method=method), timeout=20) as res:
        return res.read()


def rpc(service, name, data, token=None):
    package = f"kitsulan.{service}.v1."

    def proto(mode, body):
        message = name + ("Request" if mode == "encode" else "Response")
        return sp.check_output([
            "protoc", "-Iproto", f"--{mode}={package}{message}",
            f"proto/kitsulan/{service}/v1/{service}.proto",
        ], input=body)

    path = f"/rpc/{package}{service.title()}Service/{name}"
    return proto("decode", request(path, proto("encode", data.encode()), token)).decode()


def field(response, key):
    return re.search(r'\b' + key + r': "?([^"\s]+)', response)[1]


def create_fixture():
    logs = sp.check_output(COMPOSE + ["logs", "core"], text=True)
    code = logs.split("первоначальной настройки: ")[-1].split()[0]
    admin = field(rpc("instance", "SetupInstance",
                      f'setup_code:"{code}" instance_name:"Alpha" registration:2 '
                      f'admin_username:"admina" admin_password:"{secrets.token_hex(24)}#1a" '
                      'admin_display_name:"Admin" device_name:"Test"'), "token")
    registration = (f'username:"guestalpha" password:"{secrets.token_hex(24)}#1a" '
                    'display_name:"Guest" device_name:"Test"')
    try:
        rpc("identity", "Register", registration)
    except HTTPError as error:
        assert 400 <= error.code < 500
    else:
        raise AssertionError("Регистрация прошла без приглашения")
    invite = field(rpc("instance", "CreateInstanceInvite", "max_uses:1", admin), "code")
    guest = field(rpc("identity", "Register", registration + f' instance_invite:"{invite}"'), "token")
    guild = field(rpc("guild", "CreateGuild", 'name:"Test Alpha"', guest), "guild_id")
    created = rpc("guild", "CreateChannel", f'guild_id:{guild} name:"alpha" kind:1', guest)
    channel = "channel_id:" + field(created, "channel_id")
    payload = b"KitsuLAN Alpha integration test\n"
    ticket = rpc("message", "RequestAttachmentUpload", channel + f" size_bytes:{len(payload)}", guest)
    uploaded = request(field(ticket, "upload_url"), payload, field(ticket, "passport"), "PUT")
    digest = json.loads(uploaded)["blake3"]
    binary = "".join("\\%03o" % b for b in bytes.fromhex(digest))
    rpc("message", "SendMessage", channel + ' content:"alpha hello" '
        f'attachments{{file_name:"hello.txt" blake3:"{binary}"}}', guest)
    return guest, channel, digest, payload


def verify(guest, channel, digest, payload):
    revision = sp.check_output(["git", "rev-parse", "--short=12", "HEAD"], text=True).strip()
    assert json.loads(request("/health"))["commit"] == revision
    assert json.loads(request("/kitsulan-build.json"))["build"] == revision
    asset = re.search(r'/assets/[^"\s]+?\.js', request("/").decode())[0]
    assert len(request(asset)) > 500 and len(request("/sw.js")) > 500
    history = rpc("message", "GetHistory", channel, guest)
    assert "alpha hello" in history and "hello.txt" in history
    ticket = rpc("message", "GetAttachmentTicket", channel, guest)
    query = urlencode({"passport": field(ticket, "passport")})
    assert request(field(ticket, "blob_url") + "/" + digest + "?" + query) == payload


def main():
    os.chdir(Path(__file__).resolve().parents[1])
    env = Path("deploy/.env")
    if not __debug__ or env.exists() or Path(".env").exists():
        raise SystemExit("Используйте Python без -O и отдельную копию без .env")
    for key in list(os.environ):
        if key.startswith(("KITSULAN_", "KITSUNEBI_", "COMPOSE_")):
            del os.environ[key]
    os.environ.update(
        COMPOSE_PROJECT_NAME="kl-a1-" + secrets.token_hex(6),
        KITSULAN_PORT="28400", KITSUNEBI_PORT="28420", KITSULAN_LIVEKIT_PORT="28780",
        KITSUNEBI_PEER_PORT="127.0.0.1:26881", KITSULAN_HTTP_PORT="127.0.0.1:28080",
        KITSULAN_HTTPS_PORT="127.0.0.1:28443", KITSULAN_ICE_TCP_PORT="127.0.0.1:27881",
        KITSULAN_ICE_UDP_PORT="127.0.0.1:27882", KITSULAN_TURN_UDP_PORT="127.0.0.1:23478",
        KITSULAN_PUBLIC_URL=ORIGIN, KITSULAN_TLS="self", KITSULAN_TIME_SOURCES="off",
    )
    try:
        sp.run(INSTALL, check=True)
        assert env.stat().st_mode & 0o777 == 0o600
        original = env.read_bytes()
        fixture = create_fixture()
        verify(*fixture)
        sp.run(COMPOSE + ["down"], check=True)
        env.unlink()
        try:
            result = sp.run(INSTALL, stderr=sp.PIPE, text=True)
            assert result.returncode and "Восстановите deploy/.env" in result.stderr
            assert not env.exists()
        finally:
            env.touch(mode=0o600)
            env.write_bytes(original)
        sp.run(INSTALL, check=True)
        assert env.read_bytes() == original
        verify(*fixture)
        print("А1 — установка, приглашение, сообщение, вложение и повторный запуск прошли")
    finally:
        sp.run(COMPOSE + ["down", "--volumes", "--rmi", "local"], check=True)
        env.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
