defmodule KitsulanWeb.Rpc.SharedThemesTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Link.V1
  @service "kitsulan.link.v1.LinkService"
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp publish(ctx, css),
    do: call(ctx.conn, @service, "ShareTheme", %V1.ShareThemeRequest{css: css}, token: ctx.user)

  defp revoke(ctx, code, token),
    do:
      call(ctx.conn, @service, "RevokeSharedTheme", %V1.RevokeSharedThemeRequest{code: code},
        token: token
      )

  defp links(ctx, token),
    do: call(ctx.conn, @service, "ListSharedThemes", %V1.ListSharedThemesRequest{}, token: token)

  test "публичный снимок, повторная публикация, изоляция автора и отзыв", ctx do
    css = "/* Лиса */\n:root { --background-primary: #226699; }"

    assert {:error, "unauthenticated", _, _} =
             call(ctx.conn, @service, "ShareTheme", %V1.ShareThemeRequest{css: css})

    assert {:ok, %{theme: theme}} = publish(ctx, css)
    assert theme.size_bytes == byte_size(css)
    assert {:ok, %{theme: ^theme}} = publish(ctx, css)
    assert {:ok, %{themes: [^theme]}} = links(ctx, ctx.user)
    assert {:ok, %{themes: []}} = links(ctx, ctx.owner)
    assert {:ok, _} = revoke(ctx, theme.code, ctx.owner)
    url = "/themes/#{theme.code}.css"
    assert response(head(ctx.conn, url), 200) == ""
    res = get(ctx.conn, url)
    assert response(res, 200) == css
    assert ["no-store"] == get_resp_header(res, "cache-control")
    assert ["nosniff"] == get_resp_header(res, "x-content-type-options")
    assert ["text/css; charset=utf-8"] == get_resp_header(res, "content-type")
    assert {:ok, %{theme: other}} = publish(ctx, css <> "/* edit */")
    assert other.code != theme.code
    assert response(get(ctx.conn, url), 200) == css
    assert {:ok, _} = revoke(ctx, theme.code, ctx.user)
    assert response(head(ctx.conn, url), 404) == ""
    assert response(get(ctx.conn, url), 404) == ""
    assert {:ok, %{theme: new}} = publish(ctx, css)
    assert new.code != theme.code
    assert response(get(ctx.conn, url), 404) == ""
  end

  test "при заполненной библиотеке повтор не расходует место, отзыв освобождает его", ctx do
    alias Kitsulan.SharedThemes
    uid = ctx.user_id

    for i <- 1..100 do
      assert {:ok, _} = SharedThemes.publish(uid, "/* #{i} */")
    end

    assert {:ok, theme} = SharedThemes.publish(uid, "/* 1 */")

    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_SHARED_THEME_LIMIT}, _} =
             publish(ctx, "/* extra */")

    assert {:ok, _} = revoke(ctx, theme.code, ctx.user)
    assert {:ok, _} = publish(ctx, "/* extra */")
  end

  test "предел CSS в байтах и неверные ссылки", ctx do
    for css <- [" ", "x\0y"] do
      assert {:error, "invalid_argument", _, _} = publish(ctx, css)
    end

    css = String.duplicate("я", 4 * 1024 * 1024)
    assert {:ok, %{theme: theme}} = publish(ctx, css)
    assert response(get(ctx.conn, "/themes/#{theme.code}.css"), 200) == css
    assert {:error, "resource_exhausted", _, _} = publish(ctx, css <> "!")
    assert response(get(ctx.conn, "/themes/bad.css"), 404) == ""
    assert response(get(ctx.conn, "/themes/#{theme.code}.html"), 404) == ""
  end
end
