defmodule KitsulanWeb.EmojiStaticTest do
  use KitsulanWeb.ConnCase, async: true

  # Клиент берёт картинки эмодзи с адреса статики — это ядро (KitsulanWeb.Endpoint).
  test "картинка эмодзи — SVG с кешем на год и без исполнения", %{conn: conn} do
    conn = get(conn, "/emoji/1f600.svg?v=2")

    assert conn.status == 200
    assert [type] = get_resp_header(conn, "content-type")
    assert type =~ "image/svg+xml"
    assert get_resp_header(conn, "cache-control") == ["public, max-age=31536000, immutable"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "sandbox"
    assert conn.resp_body =~ "<svg"
  end

  test "эмодзи с модификатором — код через дефис", %{conn: conn} do
    assert get(conn, "/emoji/1f44d-1f3fb.svg").status == 200
  end

  test "неизвестного эмодзи нет", %{conn: conn} do
    assert get(conn, "/emoji/0000.svg").status == 404
  end
end
