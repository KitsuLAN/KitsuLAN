defmodule KitsulanWeb.Rpc.ShortLinkFlowTest do
  @moduledoc "Р340: команды `LinkService` и страница `/s/<код>`."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.RpcHelpers

  alias Kitsulan.{Instance, Repo}
  alias Kitsulan.Instance.{Settings, SetupCode}
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Link.V1, as: L

  @links "kitsulan.link.v1.LinkService"

  setup :put_client_ip

  setup %{conn: conn} do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    on_exit(fn -> :ets.delete_all_objects(Kitsulan.RateLimit) end)
    on_exit(fn -> Instance.settings_changed() end)

    {:ok, setup} =
      call(
        conn,
        "kitsulan.instance.v1.InstanceService",
        "SetupInstance",
        %Inst.SetupInstanceRequest{
          setup_code: SetupCode.issue(),
          instance_name: "Нора",
          admin_username: "owner",
          admin_password: "пароль-владельца",
          admin_display_name: "Хозяйка норы"
        }
      )

    {:ok, token: setup.session.token, user_id: setup.admin.user_id}
  end

  test "свой адрес: создать, та же ссылка, развернуть, список, удалить", ctx do
    create = %L.CreateShortLinkRequest{target: {:path, "/channels/1/2/3"}}
    {:ok, created} = call(ctx.conn, @links, "CreateShortLink", create, token: ctx.token)

    assert created.created
    link = created.link
    assert String.length(link.code) == 8
    assert link.target == {:path, "/channels/1/2/3"}
    assert link.author_id == ctx.user_id
    assert link.expires_at_ms == 0
    assert link.created_at_ms > 0

    {:ok, again} = call(ctx.conn, @links, "CreateShortLink", create, token: ctx.token)
    refute again.created
    assert again.link.code == link.code

    resolve = %L.ResolveShortLinkRequest{code: String.downcase(link.code)}
    {:ok, resolved} = call(ctx.conn, @links, "ResolveShortLink", resolve, token: ctx.token)
    assert resolved.link == link

    {:ok, list} =
      call(ctx.conn, @links, "ListShortLinks", %L.ListShortLinksRequest{}, token: ctx.token)

    assert list.links == [link]

    delete = %L.DeleteShortLinkRequest{code: link.code}
    {:ok, _} = call(ctx.conn, @links, "DeleteShortLink", delete, token: ctx.token)

    assert {:error, "not_found", _, _} =
             call(ctx.conn, @links, "ResolveShortLink", resolve, token: ctx.token)
  end

  test "без сессии — нельзя", ctx do
    request = %L.CreateShortLinkRequest{target: {:path, "/channels/1"}}
    assert {:error, "unauthenticated", _, _} = call(ctx.conn, @links, "CreateShortLink", request)
  end

  test "чужой сайт: выключен — причина на проводе; включён — флаг в сведениях инстанса", ctx do
    request = %L.CreateShortLinkRequest{target: {:url, "https://example.com/"}}

    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_EXTERNAL_LINKS_DISABLED}, _} =
             call(ctx.conn, @links, "CreateShortLink", request, token: ctx.token)

    {:ok, info} =
      call(
        ctx.conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Inst.GetInstanceInfoRequest{}
      )

    refute info.external_short_links

    external_links(true)

    {:ok, info} =
      call(
        ctx.conn,
        "kitsulan.instance.v1.InstanceService",
        "GetInstanceInfo",
        %Inst.GetInstanceInfoRequest{}
      )

    assert info.external_short_links

    {:ok, created} = call(ctx.conn, @links, "CreateShortLink", request, token: ctx.token)
    assert created.link.target == {:url, "https://example.com/"}
    assert created.link.expires_at_ms > created.link.created_at_ms
  end

  test "плохая цель — у поля и не тратит попытку", ctx do
    bad = %L.CreateShortLinkRequest{target: {:path, "//evil.example/"}}

    for _ <- 1..15 do
      assert {:error, "invalid_argument", %{field_violations: [%{field: "path"}]}, _} =
               call(ctx.conn, @links, "CreateShortLink", bad, token: ctx.token)
    end

    good = %L.CreateShortLinkRequest{target: {:path, "/channels/1"}}
    assert {:ok, _} = call(ctx.conn, @links, "CreateShortLink", good, token: ctx.token)
  end

  test "создание — подряд не больше 10", ctx do
    results =
      for i <- 1..11 do
        request = %L.CreateShortLinkRequest{target: {:path, "/channels/#{i}"}}
        call(ctx.conn, @links, "CreateShortLink", request, token: ctx.token)
      end

    assert Enum.count(results, &match?({:ok, _}, &1)) == 10

    assert {:error, "resource_exhausted", %{reason: :ERROR_REASON_TOO_FREQUENT} = error, _} =
             List.last(results)

    assert error.retry_after_ms > 0
  end

  describe "страница /s/<код>" do
    test "свой адрес — сразу переадресация на путь", ctx do
      link = create!(ctx, {:path, "/channels/1/2/3?x=1#m"})

      conn = get(build_conn(), "/s/#{link.code}")
      assert redirected_to(conn, 302) == "/channels/1/2/3?x=1#m"
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end

    test "чужой сайт — страница-предупреждение, без автоперехода", ctx do
      external_links(true)
      link = create!(ctx, {:url, "https://xn--e1afmkfd.xn--p1ai:8443/login?next=%2Fa#top"})

      conn =
        build_conn()
        |> put_req_header("accept-language", "ru")
        |> get("/s/#{String.downcase(link.code)}")

      body = html_response(conn, 200)
      assert body =~ "Ссылка ведёт на другой сайт"
      assert body =~ "Короткая ссылка от Хозяйка норы, "
      assert body =~ "<strong>xn--e1afmkfd.xn--p1ai:8443</strong>"
      assert body =~ "Перейти на xn--e1afmkfd.xn--p1ai:8443"
      assert body =~ ~s(href="https://xn--e1afmkfd.xn--p1ai:8443/login?next=%2Fa#top")
      assert body =~ ~s(rel="noopener noreferrer nofollow")
      assert body =~ "Не вводите там пароль от «Нора»"
      assert body =~ ~s(content="noindex, nofollow")
      refute body =~ "http-equiv"
      refute body =~ "<script"

      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "default-src 'none'"
      assert csp =~ "frame-ancestors 'none'"

      en = build_conn() |> put_req_header("accept-language", "en") |> get("/s/#{link.code}")
      assert html_response(en, 200) =~ "This link leads to another site"
    end

    test "нет ссылки, удалена, срок вышел — «Страницы нет»", ctx do
      external_links(true)
      link = create!(ctx, {:url, "https://example.com/"})

      Repo.update_all(from(l in "short_links", where: l.code == ^link.code),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)]
      )

      assert build_conn() |> get("/s/#{link.code}") |> html_response(404)
      assert build_conn() |> get("/s/AAAAAAAA") |> html_response(404)
      assert build_conn() |> get("/s/<script>") |> html_response(404)
    end
  end

  defp create!(ctx, target) do
    request = %L.CreateShortLinkRequest{target: target}
    {:ok, %{link: link}} = call(ctx.conn, @links, "CreateShortLink", request, token: ctx.token)
    link
  end

  defp external_links(on) do
    Repo.update_all(from(s in Settings, where: s.id == 1), set: [external_short_links: on])
    Instance.settings_changed()
  end
end
