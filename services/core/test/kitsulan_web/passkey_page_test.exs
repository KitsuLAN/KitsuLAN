defmodule KitsulanWeb.PasskeyPageTest do
  # Меняет `config :kitsulan, :passkeys` — не параллельно.
  use KitsulanWeb.ConnCase, async: false

  # Страница ключа доступа для приложения Tauri (Р331): ядро её только раздаёт.
  test "страница — без кеша, свой скрипт и стили, строгая политика", %{conn: conn} do
    conn = get(conn, "/passkey")

    assert html_response(conn, 200) =~ ~s(src="/passkey/passkey.js")
    assert conn.resp_body =~ ~s(href="/passkey/page.css")
    assert conn.resp_body =~ ~s(href="/passkey/passkey.css")
    assert conn.resp_body =~ ~s(data-available="true")
    assert conn.resp_body =~ Kitsulan.Instance.settings().name
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
    assert [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "default-src 'none'"
    assert csp =~ "script-src 'self'"
    assert csp =~ "frame-ancestors 'none'"

    # Ответ через ядро (Р334) скрипт отдаёт командой `/rpc` своего сервера.
    assert csp =~ "connect-src 'self'"
  end

  test "язык — первый из русского и английского в Accept-Language", %{conn: conn} do
    ru =
      conn
      |> put_req_header("accept-language", "de-DE,ru;q=0.8,en;q=0.5")
      |> get("/passkey")

    assert ru.resp_body =~ ~s(lang="ru")
    assert ru.resp_body =~ "Ключ доступа"

    en = build_conn() |> put_req_header("accept-language", "fr") |> get("/passkey")
    assert en.resp_body =~ ~s(lang="en")
    assert en.resp_body =~ "Passkey"
  end

  test "тексты для скрипта — в data-texts", %{conn: conn} do
    body =
      conn |> put_req_header("accept-language", "ru") |> get("/passkey") |> html_response(200)

    [_, json] = Regex.run(~r/data-texts="([^"]*)"/, body)
    texts = json |> unescape() |> Jason.decode!()

    assert texts["create"] =~ "{name}"
    assert texts["failed"] =~ "{error}"
    assert texts["done"] =~ "Вернитесь"
  end

  test "по голому IP ключей нет — страница так и говорит", %{conn: conn} do
    previous = Application.get_env(:kitsulan, :passkeys)
    Application.put_env(:kitsulan, :passkeys, nil)
    on_exit(fn -> Application.put_env(:kitsulan, :passkeys, previous) end)

    assert html_response(get(conn, "/passkey"), 200) =~ ~s(data-available="false")
  end

  test "скрипт и стили страницы раздаёт ядро", %{conn: conn} do
    script = get(conn, "/passkey/passkey.js")
    assert script.status == 200
    assert script.resp_body =~ "127.0.0.1"

    assert get(build_conn(), "/passkey/passkey.css").status == 200
    assert get(build_conn(), "/passkey/other.js").status == 404
  end

  # Ответ ключа через ядро (Р334): варианты и кто просит — в странице сразу.
  test "просьба ответа через ядро: варианты и кто просит — в data-relay", %{conn: conn} do
    alias Kitsulan.Identity.{PasskeyRelays, Passkeys}
    alias Kitsulan.Identity.V1, as: Id

    {:ok, options} = Passkeys.login_options()
    blob = Id.PasskeyRequestOptions.encode(KitsulanWeb.Rpc.Proto.passkey_options(options))

    device = %{name: "Ноутбук", client_kind: :desktop, client_version: "0.1.0"}
    {:ok, started} = PasskeyRelays.start(:get, options.challenge, blob, device, "10.9.8.7")

    body =
      conn
      |> put_req_header("accept-language", "ru")
      |> get("/passkey?relay=#{started.code}")
      |> html_response(200)

    [_, json] = Regex.run(~r/data-relay="([^"]*)"/, body)
    relay = json |> unescape() |> Jason.decode!()

    assert relay["code"] == started.code
    assert relay["kind"] == "get"
    assert relay["device"] == "Ноутбук"
    assert relay["client"] == "приложение для компьютера 0.1.0"
    assert relay["address"] == "10.9.8.7"
    refute relay["sameAddress"]
    assert relay["options"]["challenge"] == Base.url_encode64(options.challenge, padding: false)
    assert relay["options"]["rpId"] == "localhost"
    assert relay["options"]["allowCredentials"] == []

    # Нет такого кода — страница так и говорит.
    gone = build_conn() |> get("/passkey?relay=AAAAAAAAAAAA") |> html_response(200)
    assert gone =~ ~s(data-relay-error="gone")
    refute gone =~ "data-relay="
  end

  defp unescape(html) do
    html
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&amp;", "&")
  end
end
