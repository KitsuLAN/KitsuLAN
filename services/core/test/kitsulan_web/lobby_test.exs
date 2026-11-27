defmodule KitsulanWeb.LobbyTest do
  @moduledoc "Ш5.4в2: лобби сообщества — своя версия в потоке сообщества (Р169), правила блоков (Р170–Р172)."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Page.V1, as: P
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp update(conn, ctx, token, version, page) do
    request = %G.UpdateGuildLobbyRequest{
      guild_id: ctx.guild_id,
      expected_version: version,
      page: page
    }

    call(conn, @guilds, "UpdateGuildLobby", request, token: token)
  end

  defp block(kind), do: %P.Block{kind: kind}
  defp text(markdown), do: block({:text, %P.TextBlock{markdown: markdown}})
  defp live(limit \\ 0), do: block({:live_channels, %P.LiveChannelsBlock{limit: limit}})

  defp violation(conn, ctx, page) do
    {:error, "invalid_argument", %{field_violations: [%{field: field}]}, _} =
      update(conn, ctx, ctx.owner, 0, page)

    field
  end

  defp guild_sync(synced, guild_id), do: Enum.find(synced.guilds, &(&1.guild_id == guild_id))

  test "владелец собирает лобби: id и умолчания от сервера, событие — всем участникам",
       %{conn: conn, port: port} = ctx do
    {user, _, _} = sync(port, ctx.user)

    page = %P.Page{
      blocks: [text("Добро пожаловать"), live(), block({:members, %P.MembersBlock{}})]
    }

    {:ok, saved} = update(conn, ctx, ctx.owner, 0, page)
    assert saved.version == 1

    assert [
             %{id: a, kind: {:text, _}, audience: :AUDIENCE_EVERYONE, width: :BLOCK_WIDTH_FULL},
             %{kind: {:live_channels, %{limit: 5}}},
             %{kind: {:members, _}}
           ] = saved.page.blocks

    assert a > 0

    {_user, %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {:guild_lobby_updated, event}}}}} =
      Client.recv_until(
        user,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:guild_lobby_updated, _}}}}, &1)
      )

    assert seq > 0
    assert event.guild_id == ctx.guild_id and event.version == 1
    assert event.page == saved.page
  end

  test "править может только manage_guild; чужая версия — CONFLICT с текущим лобби",
       %{conn: conn} = ctx do
    page = %P.Page{blocks: [text("раз")]}

    assert {:error, "permission_denied", _, _} = update(conn, ctx, ctx.user, 0, page)

    {:ok, %{version: 1}} = update(conn, ctx, ctx.owner, 0, page)

    assert {:error, "aborted", _, conn} =
             update(conn, ctx, ctx.owner, 0, %P.Page{blocks: [text("два")]})

    assert %G.GuildLobbyState{version: 1, page: %{blocks: [%{kind: {:text, %{markdown: "раз"}}}]}} =
             error_detail(conn, G.GuildLobbyState)
  end

  test "правила лобби: без закрепов, объявления и аудитории новичков; пределы",
       %{conn: conn} = ctx do
    pinned =
      block(
        {:communities,
         %P.CommunitiesBlock{communities: [%P.CommunityRef{guild_id: ctx.guild_id}]}}
      )

    assert violation(conn, ctx, %P.Page{blocks: [pinned]}) == "blocks[0].communities"
    assert violation(conn, ctx, %P.Page{notice: %P.Notice{text: "срочно"}}) == "notice"

    newcomers = %P.Block{text("привет") | audience: :AUDIENCE_NEWCOMERS}
    assert violation(conn, ctx, %P.Page{blocks: [newcomers]}) == "blocks[0].audience"

    assert violation(conn, ctx, %P.Page{blocks: [live(11)]}) == "blocks[0].live_channels.limit"

    embed = fn -> block({:embed, %P.EmbedBlock{url: "https://x.example/"}}) end
    assert violation(conn, ctx, %P.Page{blocks: for(_ <- 1..4, do: embed.())}) == "blocks"

    too_many = %P.Page{blocks: for(i <- 1..21, do: text("#{i}"))}
    assert violation(conn, ctx, too_many) == "blocks"

    # На главной живые каналы не ставятся.
    home = %Kitsulan.Home.V1.UpdateInstanceHomeRequest{page: %P.Page{blocks: [live()]}}

    assert {:error, "invalid_argument",
            %{field_violations: [%{field: "blocks[0].live_channels"}]}, _} =
             call(conn, "kitsulan.home.v1.HomeService", "UpdateInstanceHome", home,
               token: ctx.owner
             )
  end

  test "Synced: версия лобби всегда, страница — только при другой версии; структура не двигается",
       %{conn: conn, port: port} = ctx do
    {_, before, _} = sync(port, ctx.user)
    structure_version = guild_sync(before, ctx.guild_id).version
    assert guild_sync(before, ctx.guild_id).lobby_version == 0
    assert guild_sync(before, ctx.guild_id).lobby == nil

    {:ok, saved} = update(conn, ctx, ctx.owner, 0, %P.Page{blocks: [text("лобби")]})

    {_, fresh, _} = sync(port, ctx.user)
    guild = guild_sync(fresh, ctx.guild_id)
    assert guild.lobby_version == 1 and guild.lobby == saved.page
    assert guild.version == structure_version

    known = %{guilds: [{ctx.guild_id, structure_version, 1}]}
    {_, same, _} = sync(port, ctx.user, :PRESENCE_STATUS_UNSPECIFIED, known)
    guild = guild_sync(same, ctx.guild_id)
    assert guild.lobby_version == 1 and guild.lobby == nil
  end
end
