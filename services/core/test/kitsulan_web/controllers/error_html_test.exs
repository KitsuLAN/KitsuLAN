defmodule KitsulanWeb.ErrorHTMLTest do
  use KitsulanWeb.ConnCase, async: true

  # Страница ошибки для браузера: браузер просит `text/html` — страница в виде страниц ядра; клиенты API
  # без `Accept`, с `*/*` или JSON — JSON, как раньше.

  @browser "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"

  test "неизвестный адрес в браузере — страница с именем сервера и общим видом", %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", @browser)
      |> put_req_header("accept-language", "ru-RU,ru;q=0.9")
      |> get("/login?handoff=1")

    body = html_response(conn, 404)
    assert body =~ ~s(lang="ru")
    assert body =~ "Страницы нет"
    assert body =~ Kitsulan.Instance.settings().name
    assert body =~ ~s(href="/passkey/page.css")
    assert body =~ ~s(href="/")
    refute body =~ "<code>"
  end

  test "язык — английский, если русского нет в Accept-Language", %{conn: conn} do
    body = conn |> put_req_header("accept", @browser) |> get("/nope") |> html_response(404)

    assert body =~ ~s(lang="en")
    assert body =~ "Page not found"
  end

  test "клиенты API получают JSON, как раньше", %{conn: conn} do
    for accept <- [nil, "*/*", "application/json"] do
      conn = if accept, do: put_req_header(conn, "accept", accept), else: conn

      assert json_response(get(conn, "/nope"), 404) == %{"errors" => %{"detail" => "Not Found"}}
    end
  end

  test "сбой — с id запроса для администратора", %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept-language", "ru")
      |> put_resp_header("x-request-id", "GO2test-request-id")

    body =
      Phoenix.Template.render_to_string(KitsulanWeb.ErrorHTML, "500", "html", %{
        status: 500,
        conn: conn
      })

    assert body =~ "Что-то пошло не так"
    assert body =~ "<code>GO2test-request-id</code>"
  end

  test "прочие коды — код и его название", %{conn: conn} do
    body =
      Phoenix.Template.render_to_string(KitsulanWeb.ErrorHTML, "403", "html", %{
        status: 403,
        conn: conn
      })

    assert body =~ "Couldn&#39;t open the page"
    assert body =~ "403 Forbidden"
  end

  test "общий вид страниц ядра отдаётся под /passkey — шлюз пускает туда ядро" do
    assert get(build_conn(), "/passkey/page.css").status == 200
  end
end
