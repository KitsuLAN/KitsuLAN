defmodule KitsulanWeb.HomeTest do
  @moduledoc "Ш5.4а: главная инстанса — поток инстанса, правка администратором, визитка."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Home.V1, as: H
  alias Kitsulan.Page.V1, as: P
  alias Kitsulan.Instance.V1, as: Inst
  alias KitsulanWeb.GatewayClient, as: Client

  @home "kitsulan.home.v1.HomeService"
  @instance "kitsulan.instance.v1.InstanceService"
  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp update(conn, token, version, page) do
    request = %H.UpdateInstanceHomeRequest{expected_version: version, page: page}
    call(conn, @home, "UpdateInstanceHome", request, token: token)
  end

  defp text(markdown), do: %P.Block{kind: {:text, %P.TextBlock{markdown: markdown}}}

  defp pinned(guild_ids),
    do: %P.Block{
      kind:
        {:communities,
         %P.CommunitiesBlock{communities: for(id <- guild_ids, do: %P.CommunityRef{guild_id: id})}}
    }

  defp event(client, kind) do
    case Client.recv_until(
           client,
           &match?(%GW.ServerFrame{kind: {:event, %{kind: {^kind, _}}}}, &1)
         ) do
      {client, %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {^kind, e}}}}} -> {client, seq, e}
      {client, :timeout} -> {client, nil, :timeout}
    end
  end

  test "администратор правит главную: id и умолчания от сервера, версия растёт",
       %{conn: conn} = ctx do
    page = %P.Page{
      blocks: [text("Привет! Правила — в #общий"), pinned([ctx.guild_id])],
      notice: %P.Notice{text: "  Сервер перезапустится в 04:00  "}
    }

    {:ok, first} = update(conn, ctx.owner, 0, page)
    assert first.version == 1
    assert [%{id: a}, %{id: b}] = first.page.blocks
    assert a > 0 and b > 0 and a != b
    assert Enum.all?(first.page.blocks, &(&1.width == :BLOCK_WIDTH_FULL))
    assert Enum.all?(first.page.blocks, &(&1.audience == :AUDIENCE_EVERYONE))
    assert first.page.notice.id > 0 and first.page.notice.text == "Сервер перезапустится в 04:00"

    # Правка той же страницы сохраняет id блоков.
    {:ok, second} = update(conn, ctx.owner, 1, first.page)
    assert second.version == 2
    assert Enum.map(second.page.blocks, & &1.id) == [a, b]
  end

  test "участник править не может; чужая версия — CONFLICT с текущей страницей",
       %{conn: conn} = ctx do
    page = %P.Page{blocks: [text("раз")]}

    assert {:error, "permission_denied", _, _} = update(conn, ctx.user, 0, page)

    {:ok, %{version: 1}} = update(conn, ctx.owner, 0, page)

    assert {:error, "aborted", _, conn} =
             update(conn, ctx.owner, 0, %P.Page{blocks: [text("два")]})

    assert %H.HomeState{version: 1, page: %{blocks: [%{kind: {:text, %{markdown: "раз"}}}]}} =
             error_detail(conn, H.HomeState)
  end

  test "пределы и закрепы: длинный текст, адрес не http, чужой инстанс, не своё сообщество",
       %{conn: conn} = ctx do
    long = text(String.duplicate("а", 4_001))

    assert {:error, "invalid_argument", %{field_violations: [%{field: "blocks[0].text"}]}, _} =
             update(conn, ctx.owner, 0, %P.Page{blocks: [long]})

    links = %P.Block{
      kind: {:links, %P.LinksBlock{links: [%P.Link{title: "Модпак", url: "javascript:alert(1)"}]}}
    }

    assert {:error, "invalid_argument", %{field_violations: [%{field: "blocks[0].links[0].url"}]},
            _} =
             update(conn, ctx.owner, 0, %P.Page{blocks: [links]})

    foreign = %P.Block{
      kind:
        {:communities,
         %P.CommunitiesBlock{communities: [%P.CommunityRef{instance_key: "ключ", guild_id: 1}]}}
    }

    assert {:error, "invalid_argument", _, _} =
             update(conn, ctx.owner, 0, %P.Page{blocks: [foreign]})

    # Сообщество, где администратор не состоит, закрепить нельзя.
    assert {:error, "invalid_argument", %{field_violations: [%{field: "blocks"}]}, _} =
             update(conn, ctx.owner, 0, %P.Page{blocks: [pinned([12_345])]})

    too_many = %P.Page{blocks: for(i <- 1..51, do: text("#{i}"))}
    assert {:error, "invalid_argument", _, _} = update(conn, ctx.owner, 0, too_many)
  end

  defp embed(url, title \\ "", height \\ 0),
    do: %P.Block{kind: {:embed, %P.EmbedBlock{url: url, title: title, height: height}}}

  defp violation(conn, ctx, blocks) do
    {:error, "invalid_argument", %{field_violations: [%{field: field}]}, _} =
      update(conn, ctx.owner, 0, %P.Page{blocks: blocks})

    field
  end

  test "встроенная страница (Р118): https на чужом домене, высота по умолчанию, не больше пяти",
       %{conn: conn} = ctx do
    {:ok, saved} =
      update(conn, ctx.owner, 0, %P.Page{
        blocks: [
          embed("https://factoriolab.github.io/", "  Калькулятор  "),
          embed("https://calc.localhost/", "", 1_200)
        ]
      })

    assert [
             %{kind: {:embed, %{title: "Калькулятор", height: 720}}},
             # Поддомен инстанса — другой origin, можно.
             %{kind: {:embed, %{height: 1_200}}}
           ] = saved.page.blocks

    assert violation(conn, ctx, [embed("http://factoriolab.github.io/")]) == "blocks[0].embed.url"

    assert violation(conn, ctx, [embed("https://user:pass@evil.example/")]) ==
             "blocks[0].embed.url"

    assert violation(conn, ctx, [embed("https://x.example/", String.duplicate("а", 101))]) ==
             "blocks[0].embed.title"

    assert violation(conn, ctx, [embed("https://x.example/", "", 100)]) ==
             "blocks[0].embed.height"

    # Домен инстанса (`PHX_HOST`, в тестах — localhost) — нельзя, в любом регистре и с портом.
    assert violation(conn, ctx, [text("раз"), embed("https://LocalHost:8443/calc")]) ==
             "blocks[1].embed.url"

    assert violation(conn, ctx, for(_ <- 1..6, do: embed("https://x.example/"))) == "blocks"
  end

  test "главная приходит в Synced по версии и событием всем сессиям",
       %{conn: conn, port: port} = ctx do
    {user, synced, _} = sync(port, ctx.user)
    assert synced.instance_version == 0 and synced.home == nil

    {:ok, %{version: 1, page: page}} =
      update(conn, ctx.owner, 0, %P.Page{blocks: [text("Привет")]})

    {_user, seq, updated} = event(user, :instance_home_updated)
    assert seq > 0
    assert updated.version == 1 and updated.page == page

    # Новая сессия без главной получает её, с той же версией — нет.
    {_, fresh, _} = sync(port, ctx.user)
    assert fresh.instance_version == 1 and fresh.home == page

    {_, known, _} = sync(port, ctx.user, :PRESENCE_STATUS_UNSPECIFIED, %{instance_version: 1})
    assert known.instance_version == 1 and known.home == nil
  end

  test "заявленный профиль журналирования доступен до входа", %{conn: conn} do
    old = Application.fetch_env!(:kitsulan, :privacy)
    on_exit(fn -> Application.put_env(:kitsulan, :privacy, old) end)

    for profile <- ~w(development standard strict) do
      Application.put_env(:kitsulan, :privacy, profile)
      {:ok, info} = call(conn, @instance, "GetInstanceInfo", %Inst.GetInstanceInfoRequest{})
      assert info.privacy_profile == profile
    end
  end

  test "визитка: описание в настройках инстанса видно до входа", %{conn: conn} = ctx do
    request = %Inst.UpdateInstanceSettingsRequest{
      description: "  Factorio и Minecraft по выходным  "
    }

    {:ok, updated} = call(conn, @instance, "UpdateInstanceSettings", request, token: ctx.owner)
    assert updated.instance.description == "Factorio и Minecraft по выходным"

    {:ok, info} = call(conn, @instance, "GetInstanceInfo", %Inst.GetInstanceInfoRequest{})
    assert info.instance.description == "Factorio и Minecraft по выходным"

    long = %Inst.UpdateInstanceSettingsRequest{description: String.duplicate("я", 201)}

    assert {:error, "invalid_argument", _, _} =
             call(conn, @instance, "UpdateInstanceSettings", long, token: ctx.owner)
  end

  # Второе сообщество владельца, где лиса не состоит, — закреплено на главной.
  defp pinned_factorio(conn, ctx) do
    {:ok, %{guild: guild}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Factorio"},
        token: ctx.owner
      )

    {:ok, _} = update(conn, ctx.owner, 0, %P.Page{blocks: [pinned([guild.guild_id])]})
    guild.guild_id
  end

  defp live(conn, token) do
    {:ok, live} = call(conn, @home, "GetHomeLive", %H.GetHomeLiveRequest{}, token: token)
    live
  end

  defp join(conn, token, guild_id),
    do:
      call(conn, @home, "JoinGuildFromHome", %H.JoinGuildFromHomeRequest{guild_id: guild_id},
        token: token
      )

  defp set_guild(conn, ctx, guild_id, changes) do
    request = struct(G.UpdateGuildRequest, [guild_id: guild_id] ++ changes)
    {:ok, _} = call(conn, @guilds, "UpdateGuild", request, token: ctx.owner)
  end

  test "вход с главной: только с согласия сообщества и без паузы инвайтов (Р114)",
       %{conn: conn, port: port} = ctx do
    factorio = pinned_factorio(conn, ctx)
    {fox, _, _} = sync(port, ctx.user)

    assert %{cards: [card], refresh_after_ms: 30_000} = live(conn, ctx.user)
    assert {card.community.guild_id, card.preview.guild.name} == {factorio, "Factorio"}
    assert {card.member, card.joinable, card.preview.member_count} == {false, false, 1}

    # Сообщество не открыло вход с главной.
    assert {:error, "permission_denied", _, _} = join(conn, ctx.user, factorio)

    set_guild(conn, ctx, factorio, join_from_home: true, invites_paused: true)
    assert %{cards: [%{joinable: false}]} = live(conn, ctx.user)
    assert {:error, "permission_denied", _, _} = join(conn, ctx.user, factorio)

    set_guild(conn, ctx, factorio, invites_paused: false)
    assert %{cards: [%{joinable: true}]} = live(conn, ctx.user)
    assert {:ok, %{guild_id: ^factorio}} = join(conn, ctx.user, factorio)

    search = %G.SearchMembersRequest{guild_id: factorio, join_sources: [:MEMBER_JOIN_SOURCE_HOME]}

    assert {:ok, %{total: 1, join_info: [source]}} =
             call(conn, @guilds, "SearchMembers", search, token: ctx.owner)

    assert {source.user_id, source.invite_code, source.inviter_id} == {ctx.user_id, "", 0}

    # Сообщество приходит событием, как при входе по инвайту.
    {_fox, _, created} = event(fox, :guild_created)
    assert created.snapshot.guild.guild_id == factorio
    assert %{cards: [%{member: true, preview: %{member_count: 2}}]} = live(conn, ctx.user)

    # Повтор — уже участник, без ошибки.
    assert {:ok, _} = join(conn, ctx.user, factorio)
  end

  test "главная не позволяет обойти подтверждение предупреждений каталога", %{conn: conn} = ctx do
    id = pinned_factorio(conn, ctx)
    set_guild(conn, ctx, id, join_from_home: true)
    assert %{cards: [%{joinable: true}]} = live(conn, ctx.user)

    for flags <- [[nsfw: true], [nsfw: false, content_warning: true]] do
      set_guild(conn, ctx, id, flags)
      assert %{cards: [%{joinable: false, member: false}]} = live(conn, ctx.user)
      assert {:error, "permission_denied", _, _} = join(conn, ctx.user, id)
    end

    set_guild(conn, ctx, id, content_warning: false)
    assert {:ok, _} = join(conn, ctx.user, id)
  end

  test "вступить можно только в закреплённое сообщество", %{conn: conn} = ctx do
    {:ok, %{guild: other}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Другое"}, token: ctx.owner)

    set_guild(conn, ctx, other.guild_id, join_from_home: true)
    assert {:error, "not_found", _, _} = join(conn, ctx.user, other.guild_id)
  end

  test "отметки главной мутацией: «видел» по максимуму, «Понятно» только включается",
       %{port: port} = ctx do
    {phone, _, _} = sync(port, ctx.user)
    {desk, _, _} = sync(port, ctx.user)

    ack = fn client, id, seen, dismiss ->
      mutation = %GW.Mutation{
        mutation_id: id,
        kind: {:ack_home, %H.AckHomeRequest{seen_version: seen, dismiss_welcome: dismiss}}
      }

      client = send_kind(client, :mutation, mutation)

      {client, %GW.ServerFrame{kind: {:mutation_result, result}}} =
        Client.recv_until(client, &match?(%GW.ServerFrame{kind: {:mutation_result, _}}, &1))

      {client, H.AckHomeResponse.decode(result.response)}
    end

    {phone, first} = ack.(phone, 1, 3, true)
    assert {first.seen_version, first.welcome_dismissed} == {3, true}

    # Старая версия и «не нажимал» с другого устройства ничего не откатывают.
    {_desk, second} = ack.(desk, 2, 1, false)
    assert {second.seen_version, second.welcome_dismissed} == {3, true}

    # Другое устройство узнаёт событием настроек, новая сессия — в Synced.
    {_phone, _, %{settings: settings}} = event(phone, :user_settings_updated)
    assert {settings.home_seen_version, settings.home_welcome_dismissed} == {3, true}

    {_, synced, _} = sync(port, ctx.user)

    assert {synced.user_settings.home_seen_version, synced.user_settings.home_welcome_dismissed} ==
             {3, true}
  end
end
