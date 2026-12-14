defmodule KitsulanWeb.LinkChannelTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.Channel
  alias Kitsulan.Repo
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"
  @link :CHANNEL_KIND_LINK
  @url "http://games:8080/турниры?team=1#week"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp create(ctx, opts \\ []) do
    req =
      struct!(
        %G.CreateChannelRequest{
          guild_id: ctx.guild_id,
          kind: @link,
          name: "Наш календарь",
          url: @url
        },
        opts
      )

    call(ctx.conn, @guilds, "CreateChannel", req, token: ctx.owner)
  end

  defp update(ctx, id, opts) do
    req = struct!(%G.UpdateChannelRequest{guild_id: ctx.guild_id, channel_id: id}, opts)
    call(ctx.conn, @guilds, "UpdateChannel", req, token: ctx.owner)
  end

  test "адреса сайтов и локальных сетей, IP и ограничения", _ do
    for url <- [
          @url,
          "https://intranet",
          "http://192.168.1.10:3000",
          "https://[fd00::1]:443/a",
          "https://example.org/a%20b?x=3&y=4#top"
        ] do
      assert {:ok, ^url} = Channel.link_url(:link, " " <> url <> " ")
    end

    for bad <- [
          nil,
          "",
          " ",
          "games:8080",
          "/internal",
          "//example.org",
          "https://",
          "https:///x",
          "https://example.org:",
          "https://a:0",
          "http://x:65536",
          "https://bad host",
          "https://a\\b",
          "http://a..b",
          "http://999.1.2.3",
          "https://user:pass@host",
          "https://a@b",
          "https://a\nb",
          "javascript:alert(1)",
          "file:///etc",
          "data:text/html,test",
          "https://a/" <> String.duplicate("x", 2040),
          "http://a/" <> String.duplicate("x\u0301", 1021)
        ] do
      assert {:error, _} = Channel.link_url(:link, bad)
    end
  end

  test "адрес виден в событиях и после подключения, переименование его сохраняет", ctx do
    {client, _, _} = sync(ctx.port, ctx.user)
    {:ok, %{channel: c}} = create(ctx)
    assert c.kind == @link and c.name == "Наш календарь" and c.url == @url

    {client, %{kind: {:event, %{kind: {:channel_created, %{channel: created}}}}}} =
      next_event(client)

    assert created.url == @url
    {client, %{kind: {:event, %{kind: {:stream_version, version}}}}} = next_event(client)
    assert version.id == ctx.guild_id
    id = c.channel_id
    url = "https://192.168.1.10:8443/events"

    assert {:ok, %{channel: %{url: ^url}}} =
             update(ctx, id,
               url: url,
               nsfw: true,
               content_warning: true,
               content_warning_text: "Внешний сайт"
             )

    {client, %{kind: {:event, %{kind: {:channel_updated, %{channel: changed}}}}}} =
      next_event(client)

    assert changed.url == url and changed.nsfw and changed.content_warning
    Client.close(client)
    assert {:ok, %{channel: %{url: ^url}}} = update(ctx, id, name: "Игровой сервер")
    assert Repo.get!(Channel, id).url == url
    {client, synced, _} = sync(ctx.port, ctx.user)
    guild = Enum.find(synced.guilds, &(&1.guild_id == ctx.guild_id))
    assert Enum.find(guild.structure.channels, &(&1.channel_id == id)).url == url
    refute Enum.any?(synced.read_states, &(&1.channel_id == id))
    refute Enum.any?(synced.channel_states, &(&1.channel_id == id))
    Client.close(client)
  end

  test "создание и изменение требуют прав, у ссылки нет сообщений и веток", ctx do
    member = %{ctx | owner: ctx.user}
    assert {:error, "permission_denied", _, _} = create(member)
    assert {:error, "invalid_argument", _, _} = create(ctx, url: "")
    assert {:error, "invalid_argument", _, _} = create(ctx, kind: :CHANNEL_KIND_TEXT)
    assert {:error, "invalid_argument", _, _} = create(ctx, slowmode_ms: 500)
    {:ok, %{channel: c}} = create(ctx)
    id = c.channel_id
    assert {:error, "permission_denied", _, _} = update(member, id, url: "http://changed")

    for patch <- [
          [url: ""],
          [url: "file:///x"],
          [kind: :CHANNEL_KIND_TEXT],
          [default_auto_archive_minutes: 60]
        ] do
      assert {:error, "invalid_argument", _, _} = update(ctx, id, patch)
    end

    assert Repo.get!(Channel, id).url == @url

    assert {:error, "invalid_argument", _, _} =
             call(
               ctx.conn,
               "kitsulan.message.v1.MessageService",
               "SendMessage",
               %Kitsulan.Message.V1.SendMessageRequest{channel_id: id, content: "нет чата"},
               token: ctx.owner
             )

    assert {:error, "invalid_argument", _, _} =
             call(
               ctx.conn,
               "kitsulan.thread.v1.ThreadService",
               "CreateThread",
               %Kitsulan.Thread.V1.CreateThreadRequest{
                 channel_id: id,
                 name: "ветка",
                 kind: :THREAD_KIND_PUBLIC
               },
               token: ctx.owner
             )
  end

  test "права категории скрывают ссылку от участника", ctx do
    rule = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id,
      deny: Kitsulan.Guilds.Permissions.mask([:view_channel])
    }

    {:ok, %{channel: category}} =
      create(ctx, kind: :CHANNEL_KIND_CATEGORY, url: "", overwrites: [rule])

    {:ok, %{channel: link}} = create(ctx, parent_id: category.channel_id)
    {client, synced, _} = sync(ctx.port, ctx.user)
    guild = Enum.find(synced.guilds, &(&1.guild_id == ctx.guild_id))
    refute Enum.any?(guild.structure.channels, &(&1.channel_id == link.channel_id))
    Client.close(client)
  end

  test "начальные каналы и импорт шаблона проверяют и сохраняют адрес", ctx do
    for url <- [@url, "javascript:alert(1)"] do
      initial = %G.InitialChannel{kind: @link, name: "График", url: url}

      template = %G.GuildTemplate{
        channels: [%G.TemplateChannel{kind: @link, name: "График", url: url}]
      }

      for opts <- [[template: template], [initial_channels: [initial]]] do
        req = struct!(%G.CreateGuildRequest{name: "Клуб"}, opts)
        result = call(ctx.conn, @guilds, "CreateGuild", req, token: ctx.owner)

        if url == @url do
          assert {:ok, %{guild: guild}} = result
          assert Repo.get_by!(Channel, guild_id: guild.guild_id, kind: :link).url == url
        else
          assert {:error, "invalid_argument", _, _} = result
        end
      end
    end
  end
end
