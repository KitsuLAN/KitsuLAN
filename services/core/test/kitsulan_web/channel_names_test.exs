defmodule KitsulanWeb.ChannelNamesTest do
  @moduledoc """
  Правила имён каналов (паритет 2.3, Р364): без «гибких имён» имена текстовых и новостных каналов — по правилам
  Fluxer; выключили флажок — переименовываются и существующие.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.ChannelNames

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp set(conn, ctx, fields) do
    request = struct(%G.UpdateGuildRequest{guild_id: ctx.guild_id}, fields)
    call(conn, @guilds, "UpdateGuild", request, token: ctx.owner)
  end

  defp create(conn, ctx, kind, name) do
    request = %G.CreateChannelRequest{guild_id: ctx.guild_id, kind: kind, name: name}
    {:ok, %{channel: channel}} = call(conn, @guilds, "CreateChannel", request, token: ctx.owner)
    channel
  end

  defp names(guild_id) do
    {:ok, state} = Kitsulan.Guilds.state(guild_id)
    Map.new(state.channels, fn {id, channel} -> {id, channel.name} end)
  end

  test "правила Fluxer" do
    assert ChannelNames.normalize("  Общий   Чат  ") == "общий-чат"
    assert ChannelNames.normalize("Q&A: «вопросы»?") == "qa-«вопросы»"
    assert ChannelNames.normalize("a\fb" <> <<0x202E::utf8>> <> "c") == "abc"
    assert ChannelNames.normalize("tab\tи\nстрока") == "tab-и-строка"
    assert ChannelNames.normalize("!!!") == "-"
    assert ChannelNames.normalize("уже-так_и_есть") == "уже-так_и_есть"
  end

  test "новое сообщество — без гибких имён: текстовые и новостные по правилам",
       %{conn: conn} = ctx do
    request = %G.CreateGuildRequest{
      name: "Будка",
      initial_channels: [
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "Общий Чат"},
        %G.InitialChannel{kind: :CHANNEL_KIND_NEWS, name: "Новости!"},
        %G.InitialChannel{kind: :CHANNEL_KIND_VOICE, name: "Голос Будки"},
        %G.InitialChannel{kind: :CHANNEL_KIND_CATEGORY, name: "Всё Прочее"}
      ]
    }

    {:ok, %{guild: guild}} = call(conn, @guilds, "CreateGuild", request, token: ctx.owner)
    refute guild.flexible_channel_names

    assert guild.guild_id |> names() |> Map.values() |> Enum.sort() ==
             Enum.sort(["общий-чат", "новости", "Голос Будки", "Всё Прочее"])
  end

  test "канал создают и переименовывают — имя по правилам; с гибкими именами — как есть",
       %{conn: conn} = ctx do
    text = create(conn, ctx, :CHANNEL_KIND_TEXT, "Мой Канал")
    assert text.name == "мой-канал"
    assert create(conn, ctx, :CHANNEL_KIND_VOICE, "Мой Голос").name == "Мой Голос"

    rename = %G.UpdateChannelRequest{
      guild_id: ctx.guild_id,
      channel_id: text.channel_id,
      name: "Снова Канал"
    }

    assert {:ok, %{channel: %{name: "снова-канал"}}} =
             call(conn, @guilds, "UpdateChannel", rename, token: ctx.owner)

    assert {:ok, %{guild: %{flexible_channel_names: true}}} =
             set(conn, ctx, flexible_channel_names: true)

    assert create(conn, ctx, :CHANNEL_KIND_TEXT, "Свободное Имя").name == "Свободное Имя"

    assert {:ok, %{channel: %{name: "Снова Канал"}}} =
             call(conn, @guilds, "UpdateChannel", rename, token: ctx.owner)
  end

  test "гибкие имена выключили — существующие каналы переименованы, событие каждому; в журнале",
       %{conn: conn, port: port} = ctx do
    {:ok, _} = set(conn, ctx, flexible_channel_names: true)
    free = create(conn, ctx, :CHANNEL_KIND_TEXT, "Свободное Имя")
    voice = create(conn, ctx, :CHANNEL_KIND_VOICE, "Голос Будки")
    {owner, _, _} = sync(port, ctx.owner)

    assert {:ok, %{guild: %{flexible_channel_names: false}}} =
             set(conn, ctx, flexible_channel_names: false)

    names = names(ctx.guild_id)
    assert names[free.channel_id] == "свободное-имя"
    assert names[voice.channel_id] == "Голос Будки"
    assert names[ctx.public] == "общий"

    {owner, %GW.ServerFrame{kind: {:event, %{kind: {:guild_updated, _}}}}} = next_event(owner)

    {_owner, %GW.ServerFrame{kind: {:event, %{kind: {:channel_updated, %{channel: renamed}}}}}} =
      next_event(owner)

    assert {renamed.channel_id, renamed.name} == {free.channel_id, "свободное-имя"}

    # Повтор — переименовывать нечего.
    {:ok, _} = set(conn, ctx, flexible_channel_names: false)

    log = %G.ListAuditLogRequest{guild_id: ctx.guild_id, action: :AUDIT_ACTION_GUILD_UPDATE}
    {:ok, %{entries: entries}} = call(conn, @guilds, "ListAuditLog", log, token: ctx.owner)

    assert Enum.any?(entries, fn entry ->
             Enum.any?(
               entry.changes,
               &(&1.key == "flexible_channel_names" and &1.new_json == "false")
             )
           end)
  end
end
