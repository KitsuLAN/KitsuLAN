"""Приёмка А1 на отдельной копии репозитория без deploy/.env. Нужны Python 3 и protoc."""
import base64
import versions
import hmac
import json
import time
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


def request(path, data=None, token=None, method=None, extra_headers=None):
    if path.startswith("/"):
        path = ORIGIN + path
    if not path.startswith(ORIGIN + "/"):
        raise ValueError("Ожидался адрес тестового стенда")
    headers = {"Content-Type": "application/proto" if "/rpc/" in path else "text/plain"}
    headers.update(extra_headers or {})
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


def denied(action, expected=403):
    try:
        action()
    except HTTPError as error:
        assert error.code == expected, error.code
        return
    raise AssertionError("Ожидался отказ в доступе")


def admin_login():
    command = COMPOSE + ["exec", "-T", "core", "kitsulan-admin", "setup-code"]
    code = sp.check_output(command, text=True).strip()
    assert re.fullmatch(r"[A-Z0-9]{5}-[A-Z0-9]{5}", code)
    password = secrets.token_hex(24) + "#1a"
    admin = field(rpc("instance", "SetupInstance",
                      f'setup_code:"{code}" instance_name:"Alpha" registration:2 '
                      f'admin_username:"admina" admin_password:"{password}" '
                      'admin_display_name:"Admin" device_name:"Test"'), "token")
    assert "уже настроен" in sp.check_output(command, text=True)
    key = secrets.token_bytes(20)
    secret = base64.b32encode(key).decode()

    def totp():
        digest = hmac.digest(key, (int(time.time()) // 30).to_bytes(8, "big"), "sha1")
        offset = digest[-1] & 15
        value = int.from_bytes(digest[offset:offset + 4], "big") & 0x7fffffff
        return f"{value % 1000000:06}"

    first = totp()
    rpc("identity", "EnableTotp",
        f'secret:"{secret}" code:"{first}" password:"{password}"', admin)
    # Код активации уже использован. Дождаться следующего интервала TOTP.
    while totp() == first:
        time.sleep(0.5)
    challenge = rpc("identity", "Login",
                    f'username:"admina" password:"{password}" device_name:"Second"')
    assert "session {" not in challenge and "totp: true" in challenge
    ticket = field(challenge, "ticket")
    login = rpc("identity", "LoginSecondFactor", f'ticket:"{ticket}" code:"{totp()}"')
    second = field(login, "token")
    rpc("identity", "GetAccount", "", second)
    rpc("identity", "RevokeDevice", "device_id:" + field(login, "device_id"), admin)
    denied(lambda: rpc("identity", "GetAccount", "", second), 401)
    return admin, [code, password, admin, secret, ticket, second]


def create_fixture():
    admin, private = admin_login()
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
    sent = rpc("message", "SendMessage", channel + ' content:"alpha hello" '
               f'attachments{{file_name:"hello.txt" blake3:"{binary}"}}', guest)
    attachment = channel + f' message_id:{field(sent, "message_id")} blake3:"{binary}"'
    denied(lambda: rpc("message", "GetAttachmentTicket", attachment, admin), 404)
    denied(lambda: rpc("message", "GetAttachmentTicket", channel, guest), 400)
    return guest, channel, attachment, digest, payload, private + [
        guest, invite, field(ticket, "passport"), "alpha hello", "hello.txt", "a2-private-marker",
    ]


def verify(guest, channel, attachment, digest, payload, private):
    denied(lambda: request("/admin/login"))
    denied(lambda: request("/admin/live/websocket"))
    denied(lambda: request("/admin/a2-private-marker?ticket=a2-private-marker"))
    revision = sp.check_output(["git", "rev-parse", "--short=12", "HEAD"], text=True).strip()
    health = json.loads(request("/health"))
    web = json.loads(request("/kitsulan-build.json"))
    assert health["commit"] == web["build"] == revision
    label = versions.display(versions.VERSION, versions.number(), revision)
    assert health["display_version"] == web["display_version"] == label
    for _ in range(35):
        ready = json.loads(sp.check_output(COMPOSE + ["exec", "-T", "core", "curl", "-fs",
                                                      "http://localhost:4000/readyz"]))
        if versions.compatible(ready, web, versions.number()):
            break
        time.sleep(1)
    else:
        raise AssertionError("Сборки расходятся с release.json")
    print("Проверены версии", label, flush=True)
    asset = re.search(r'/assets/[^"\s]+?\.js', request("/").decode())[0]
    assert len(request(asset)) > 500 and len(request("/sw.js")) > 500
    history = rpc("message", "GetHistory", channel, guest)
    assert "alpha hello" in history and "hello.txt" in history
    ticket = rpc("message", "GetAttachmentTicket", attachment, guest)
    query = urlencode({"passport": field(ticket, "passport")})
    assert request(field(ticket, "blob_url") + "/" + digest + "?" + query) == payload
    logs = sp.check_output(COMPOSE + ["logs", "--no-color"], text=True)
    assert "Код первоначальной настройки" not in logs
    assert not any(value in logs for value in private + [field(ticket, "passport")])
    assert "HTTP/" not in sp.check_output(COMPOSE + ["logs", "--no-color", "edge"], text=True)


def check_configuration():
    for mode in ("on", "off"):
        env = dict(os.environ, KITSULAN_KND1=mode)
        config = json.loads(sp.check_output(COMPOSE + ["config", "--format", "json"], env=env))
        args = config["services"]["kitsunebi"]["build"]["args"]
        assert args["KITSUNEBI_KND1"] == mode
        assert args["KITSUNEBI_SDK_REVISION"] == versions.LIB["revision"]
        policy = config["services"]["kitsunebi"]["environment"]
        assert [policy["KITSUNEBI_UPDATE_" + key] for key in ("BASES", "EVICT", "BYTES_PER_MS")] == ["1", "0", "0"]
    options = dict(KITSUNEBI_UPDATE_BASES="8", KITSUNEBI_UPDATE_EVICT="1", KITSUNEBI_UPDATE_BYTES_PER_MS="128")
    env = {**os.environ, **options}
    sp.run(["deploy/check-alpha.sh"], env=env, check=True)
    config = json.loads(sp.check_output(COMPOSE + ["config", "--format", "json"], env=env))
    assert options.items() <= config["services"]["kitsunebi"]["environment"].items()
    for key, value in (("KITSULAN_DB_PASSWORD", "kitsulan"),
                       ("KITSULAN_DB_APP_PASSWORD", "kitsulan_app"),
                       ("KITSULAN_PRIVACY", "unknown"),
                       ("KITSULAN_KND1", "unknown"),
                       ("KITSUNEBI_UPDATE_BASES", "0"),
                       ("KITSUNEBI_UPDATE_BASES", "9"),
                       ("KITSUNEBI_UPDATE_EVICT", "on"),
                       ("KITSUNEBI_UPDATE_BYTES_PER_MS", "-1"),
                       ("KITSULAN_RESOURCE_PROFILE", "unknown"),
                       ("KITSUNEBI_DISK_RESERVE_BYTES", "0"),
                       ("KITSULAN_ADMIN_ALLOW", "0.0.0.0/0"),
                       ("KITSULAN_FRONT_PROXIES", "192.0.2.0/24")):
        result = sp.run(["deploy/check-alpha.sh"], env={**os.environ, key: value},
                        stderr=sp.PIPE, text=True)
        assert result.returncode and key in result.stderr
    # Проверяем публикацию портов в штатном Compose, без тестовых привязок.
    env = {k: v for k, v in os.environ.items() if not k.endswith("_PORT")}
    services = json.loads(sp.check_output(COMPOSE + ["config", "--format", "json"], env=env))["services"]
    public = {(name, port["target"], port["protocol"])
              for name, service in services.items() for port in service.get("ports", [])
              if port.get("host_ip") != "127.0.0.1"}
    assert public == {("edge", 80, "tcp"), ("edge", 443, "tcp"), ("edge", 443, "udp"),
                      ("livekit", 7881, "tcp"), ("livekit", 7882, "udp"), ("livekit", 3478, "udp")}


def check_proxy():
    # Только в тестовой сети контейнер core играет роль внешнего прокси.
    core = sp.check_output(COMPOSE + ["ps", "-q", "core"], text=True).strip()
    ip = sp.check_output(["docker", "inspect", "-f",
                          "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}",
                          core], text=True).strip()
    allowed = "192.0.2.17"
    env = dict(os.environ, KITSULAN_FRONT_PROXIES=ip, KITSULAN_PRIVACY="standard",
               KITSULAN_ADMIN_ALLOW="192.0.2.0/24,198.51.100.42")
    sp.run(COMPOSE + ["up", "-d", "--no-deps", "edge"], env=env, check=True)

    def status(address, host="localhost"):
        return sp.check_output(COMPOSE + [
            "exec", "-T", "core", "curl", "-ksS", "--retry", "5", "--retry-connrefused",
            "--connect-to", "localhost:443:edge:443", "-H", "X-Real-IP: " + address, "-H", "Host: " + host,
            "-o", "/dev/null", "-w", "%{http_code}", "https://localhost/admin/login",
        ], text=True).strip()

    time.sleep(1)
    assert status(allowed) == "200"
    assert status("198.51.100.42") == "200"
    assert status("198.51.100.43") == "403"
    assert status("") == "403"
    assert status(allowed, "wrong.invalid") == "403"
    # Публичный вход без доверенного прокси не принимает переданный адрес.
    denied(lambda: request("/admin/login", extra_headers={"X-Real-IP": allowed}))
    denied(lambda: request("/admin/a2-private-marker?ticket=a2-private-marker"))
    logs = sp.check_output(COMPOSE + ["logs", "--no-color", "edge"], text=True)
    assert "HTTP/" in logs and "a2-private-marker" not in logs
    assert allowed not in logs and ip not in logs

    env["KITSULAN_PRIVACY"] = "development"
    sp.run(COMPOSE + ["up", "-d", "--no-deps", "edge"], env=env, check=True)
    time.sleep(1)
    assert status(allowed) == "200"
    denied(lambda: request("/admin/a2-private-marker?ticket=a2-private-marker"))
    logs = sp.check_output(COMPOSE + ["logs", "--no-color", "edge"], text=True)
    assert ip in logs and "a2-private-marker" not in logs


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
        KITSULAN_PRIVACY="strict", KITSULAN_PUBLIC_URL=ORIGIN, KITSULAN_TLS="self", KITSULAN_TIME_SOURCES="off",
    )
    try:
        sp.run(INSTALL, check=True)
        assert env.stat().st_mode & 0o777 == 0o600
        original = env.read_bytes()
        check_configuration()
        info = rpc("instance", "GetInstanceInfo", "")
        assert field(info, "privacy_profile") == "strict"
        assert int(field(info, "max_screen_share_bitrate")) == 4_000_000
        assert int(field(info, "max_attachment_bytes")) == 256 * 1024 * 1024
        fixture = create_fixture()
        verify(*fixture)
        check_proxy()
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
        print("А1 и А2 — установка, доступ, журналы и повторный запуск проверены")
    finally:
        sp.run(COMPOSE + ["down", "--volumes", "--rmi", "local"], check=True)
        env.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
