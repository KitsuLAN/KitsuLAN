defmodule KitsulanWeb.LinkPageTest do
  use KitsulanWeb.ConnCase, async: true

  alias Kitsulan.Identity.{Handoff, PasskeyRelays, Passkeys}
  alias Kitsulan.Identity.V1, as: Id

  @device %{name: "Ноутбук", client_kind: :desktop, client_version: "0.1.0"}

  # Короткие ссылки кодов (Р340): `/d/<код>` ведёт туда, где код ждут.
  describe "/d/<код>" do
    test "вход с другого устройства — на страницу подтверждения с кодом и адресом сервера", %{
      conn: conn
    } do
      %{code: code} = Handoff.start(@device, "10.0.0.5")
      grouped = code |> String.downcase() |> String.graphemes() |> Enum.chunk_every(4)
      grouped = grouped |> Enum.map(&Enum.join/1) |> Enum.join("-")

      conn =
        conn
        |> Map.put(:host, "chat.example.com")
        |> put_req_header("x-forwarded-proto", "https")
        |> get("/d/#{grouped}")

      assert redirected_to(conn, 302) ==
               "/login?handoff=1&code=#{code}&api=https%3A%2F%2Fchat.example.com"

      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
    end

    test "без шлюза — схема и порт запроса", %{conn: conn} do
      %{code: code} = Handoff.start(@device, "10.0.0.5")
      conn = conn |> Map.merge(%{host: "192.168.1.20", port: 4100}) |> get("/d/#{code}")

      assert redirected_to(conn, 302) ==
               "/login?handoff=1&code=#{code}&api=http%3A%2F%2F192.168.1.20%3A4100"
    end

    test "ответ ключа через ядро — на страницу ключа", %{conn: conn} do
      {:ok, options} = Passkeys.login_options()
      blob = Id.PasskeyRequestOptions.encode(KitsulanWeb.Rpc.Proto.passkey_options(options))
      {:ok, started} = PasskeyRelays.start(:get, options.challenge, blob, @device, "10.0.0.5")

      conn = get(conn, "/d/#{started.code}")
      assert redirected_to(conn, 302) == "/passkey?relay=#{started.code}"
    end

    test "просмотров не тратит: сведения кода после ссылки — как раньше", %{conn: conn} do
      %{code: code} = Handoff.start(@device, "10.0.0.5")

      for _ <- 1..5, do: assert(get(build_conn(), "/d/#{code}").status == 302)

      user = insert_user!()
      assert {:ok, _} = Handoff.view(user, code)
      assert get(conn, "/d/#{code}").status == 302
    end

    test "нет кода, чужие знаки, решённый код — страница «Страницы нет»", %{conn: conn} do
      missing = conn |> put_req_header("accept-language", "ru") |> get("/d/AAAAAAAAAAAA")
      assert html_response(missing, 404) =~ "Страницы нет"

      assert build_conn() |> get("/d/not-a-code") |> html_response(404)
      assert build_conn() |> get("/d/AAAA") |> html_response(404)

      %{code: code} = Handoff.start(@device, "10.0.0.5")
      user = insert_user!()
      {:ok, _} = Handoff.view(user, code)
      :ok = Handoff.deny(user, code)
      assert build_conn() |> get("/d/#{code}") |> html_response(404)
    end

    test "открытий с одного адреса — не больше 60 в минуту", %{conn: _conn} do
      # Лимит задан на фиксированное окно. Не начинаем серию на границе двух минут.
      left = 60_000 - Integer.mod(System.monotonic_time(:millisecond), 60_000)
      if left < 2_000, do: Process.sleep(left + 1)

      ip = {10, 77, rem(System.unique_integer([:positive]), 250), 1}

      statuses =
        for _ <- 1..61 do
          build_conn() |> Map.put(:remote_ip, ip) |> get("/d/AAAAAAAAAAAA") |> Map.get(:status)
        end

      assert Enum.count(statuses, &(&1 == 404)) == 60
      assert List.last(statuses) == 429

      limited = build_conn() |> Map.put(:remote_ip, ip) |> get("/d/AAAAAAAAAAAA")
      assert [seconds] = get_resp_header(limited, "retry-after")
      assert String.to_integer(seconds) in 1..60
    end
  end

  defp insert_user! do
    Kitsulan.Repo.insert!(%Kitsulan.Identity.User{
      id: Kitsulan.Snowflake.next_id(),
      username: "u#{System.unique_integer([:positive])}",
      display_name: "Человек"
    })
  end
end
