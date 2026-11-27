defmodule KitsulanWeb.HomeTest do
  @moduledoc "Ш5.4а: главная инстанса — поток инстанса, правка администратором, визитка."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Home.V1, as: H
  alias Kitsulan.Instance.V1, as: Inst
  alias KitsulanWeb.GatewayClient, as: Client

  @home "kitsulan.home.v1.HomeService"
  @instance "kitsulan.instance.v1.InstanceService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp update(conn, token, version, page) do
    request = %H.UpdateInstanceHomeRequest{expected_version: version, page: page}
    call(conn, @home, "UpdateInstanceHome", request, token: token)
  end

  defp text(markdown), do: %H.HomeBlock{kind: {:text, %H.HomeText{markdown: markdown}}}

  defp pinned(guild_ids),
    do: %H.HomeBlock{
      kind:
        {:communities,
         %H.HomeCommunities{communities: for(id <- guild_ids, do: %H.CommunityRef{guild_id: id})}}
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
    page = %H.HomePage{
      blocks: [text("Привет! Правила — в #общий"), pinned([ctx.guild_id])],
      notice: %H.HomeNotice{text: "  Сервер перезапустится в 04:00  "}
    }

    {:ok, first} = update(conn, ctx.owner, 0, page)
    assert first.version == 1
    assert [%{id: a}, %{id: b}] = first.page.blocks
    assert a > 0 and b > 0 and a != b
    assert Enum.all?(first.page.blocks, &(&1.width == :HOME_BLOCK_WIDTH_FULL))
    assert Enum.all?(first.page.blocks, &(&1.audience == :HOME_AUDIENCE_EVERYONE))
    assert first.page.notice.id > 0 and first.page.notice.text == "Сервер перезапустится в 04:00"

    # Правка той же страницы сохраняет id блоков.
    {:ok, second} = update(conn, ctx.owner, 1, first.page)
    assert second.version == 2
    assert Enum.map(second.page.blocks, & &1.id) == [a, b]
  end

  test "участник править не может; чужая версия — CONFLICT с текущей страницей",
       %{conn: conn} = ctx do
    page = %H.HomePage{blocks: [text("раз")]}

    assert {:error, "permission_denied", _, _} = update(conn, ctx.user, 0, page)

    {:ok, %{version: 1}} = update(conn, ctx.owner, 0, page)

    assert {:error, "aborted", _, conn} =
             update(conn, ctx.owner, 0, %H.HomePage{blocks: [text("два")]})

    assert %H.HomeState{version: 1, page: %{blocks: [%{kind: {:text, %{markdown: "раз"}}}]}} =
             error_detail(conn, H.HomeState)
  end

  test "пределы и закрепы: длинный текст, адрес не http, чужой инстанс, не своё сообщество",
       %{conn: conn} = ctx do
    long = text(String.duplicate("а", 4_001))

    assert {:error, "invalid_argument", %{field_violations: [%{field: "blocks[0].text"}]}, _} =
             update(conn, ctx.owner, 0, %H.HomePage{blocks: [long]})

    links = %H.HomeBlock{
      kind:
        {:links, %H.HomeLinks{links: [%H.HomeLink{title: "Модпак", url: "javascript:alert(1)"}]}}
    }

    assert {:error, "invalid_argument", %{field_violations: [%{field: "blocks[0].links[0].url"}]},
            _} =
             update(conn, ctx.owner, 0, %H.HomePage{blocks: [links]})

    foreign = %H.HomeBlock{
      kind:
        {:communities,
         %H.HomeCommunities{communities: [%H.CommunityRef{instance_key: "ключ", guild_id: 1}]}}
    }

    assert {:error, "invalid_argument", _, _} =
             update(conn, ctx.owner, 0, %H.HomePage{blocks: [foreign]})

    # Сообщество, где администратор не состоит, закрепить нельзя.
    assert {:error, "invalid_argument", %{field_violations: [%{field: "blocks"}]}, _} =
             update(conn, ctx.owner, 0, %H.HomePage{blocks: [pinned([12_345])]})

    too_many = %H.HomePage{blocks: for(i <- 1..51, do: text("#{i}"))}
    assert {:error, "invalid_argument", _, _} = update(conn, ctx.owner, 0, too_many)
  end

  test "главная приходит в Synced по версии и событием всем сессиям",
       %{conn: conn, port: port} = ctx do
    {user, synced, _} = sync(port, ctx.user)
    assert synced.instance_version == 0 and synced.home == nil

    {:ok, %{version: 1, page: page}} =
      update(conn, ctx.owner, 0, %H.HomePage{blocks: [text("Привет")]})

    {_user, seq, updated} = event(user, :instance_home_updated)
    assert seq > 0
    assert updated.version == 1 and updated.page == page

    # Новая сессия без главной получает её, с той же версией — нет.
    {_, fresh, _} = sync(port, ctx.user)
    assert fresh.instance_version == 1 and fresh.home == page

    {_, known, _} = sync(port, ctx.user, :PRESENCE_STATUS_UNSPECIFIED, %{instance_version: 1})
    assert known.instance_version == 1 and known.home == nil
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
end
