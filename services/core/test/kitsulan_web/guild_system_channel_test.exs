defmodule KitsulanWeb.GuildSystemChannelTest do
  @moduledoc """
  Настройки сообщества, шаг 1 (паритет 2.3, Р364): системный канал и «участник вошёл», AFK-канал и время до
  переноса, корона владельца.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.Message
  alias Kitsulan.Repo

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp set(conn, ctx, fields) do
    call(
      conn,
      @guilds,
      "UpdateGuild",
      struct(%G.UpdateGuildRequest{guild_id: ctx.guild_id}, fields), token: ctx.owner)
  end

  defp joins(channel_id) do
    Repo.all(
      from m in Message,
        where: m.channel_id == ^channel_id and m.kind == :member_joined,
        order_by: m.id
    )
  end

  defp rejoin(conn, ctx) do
    {:ok, _} =
      call(conn, @guilds, "LeaveGuild", %G.LeaveGuildRequest{guild_id: ctx.guild_id},
        token: ctx.user
      )

    {:ok, %{invite: invite}} =
      call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    {:ok, _} =
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
        token: ctx.user
      )
  end

  defp voice_channel(conn, ctx) do
    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_VOICE,
      name: "голос"
    }

    {:ok, %{channel: channel}} = call(conn, @guilds, "CreateChannel", create, token: ctx.owner)
    channel.channel_id
  end

  test "новое сообщество — системный канал первый текстовый; вход пишется туда",
       %{conn: conn} = ctx do
    create = %G.CreateGuildRequest{
      name: "Будка",
      initial_channels: [
        %G.InitialChannel{kind: :CHANNEL_KIND_VOICE, name: "голос"},
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "чат"}
      ]
    }

    {:ok, %{guild: created}} = call(conn, @guilds, "CreateGuild", create, token: ctx.owner)
    {:ok, state} = Kitsulan.Guilds.state(created.guild_id)
    assert %{kind: :text, name: "чат"} = state.channels[created.system_channel_id]

    # Мир — без системного канала: вход молча.
    rejoin(conn, ctx)
    assert [] = joins(ctx.public)

    {:ok, _} = set(conn, ctx, system_channel_id: ctx.public)
    rejoin(conn, ctx)
    assert [%{author_id: author} = notice] = joins(ctx.public)
    assert author == ctx.user_id

    # Системное сообщение не правится, даже автором.
    edit = %M.EditMessageRequest{channel_id: ctx.public, message_id: notice.id, content: "привет"}

    assert {:error, "permission_denied", _, _} =
             call(conn, @messages, "EditMessage", edit, token: ctx.user)
  end

  test "сообщения о входе выключены — вход молча", %{conn: conn} = ctx do
    assert {:ok, %{guild: %{suppress_join_notices: true}}} =
             set(conn, ctx, system_channel_id: ctx.public, suppress_join_notices: true)

    rejoin(conn, ctx)
    assert [] = joins(ctx.public)

    {:ok, _} = set(conn, ctx, suppress_join_notices: false)
    rejoin(conn, ctx)
    assert [_] = joins(ctx.public)
  end

  test "каналы настроек — нужного вида; время до переноса — 60–3600 с", %{conn: conn} = ctx do
    voice = voice_channel(conn, ctx)

    assert {:error, "invalid_argument", _, _} = set(conn, ctx, system_channel_id: voice)
    assert {:error, "invalid_argument", _, _} = set(conn, ctx, afk_channel_id: ctx.public)
    assert {:error, "invalid_argument", _, _} = set(conn, ctx, afk_channel_id: 12_345)
    assert {:error, "invalid_argument", _, _} = set(conn, ctx, afk_timeout_s: 30)

    assert {:ok, %{guild: guild}} =
             set(conn, ctx,
               system_channel_id: ctx.secret,
               afk_channel_id: voice,
               afk_timeout_s: 900,
               hide_owner_crown: true
             )

    assert %{system_channel_id: secret, afk_channel_id: ^voice, afk_timeout_s: 900} = guild
    assert secret == ctx.secret and guild.hide_owner_crown

    # Без права — нельзя.
    request = %G.UpdateGuildRequest{guild_id: ctx.guild_id, afk_timeout_s: 60}

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "UpdateGuild", request, token: ctx.user)
  end

  test "удалили канал — место в настройках свободно; изменения — в журнале",
       %{conn: conn} = ctx do
    voice = voice_channel(conn, ctx)
    {:ok, _} = set(conn, ctx, afk_channel_id: voice, system_channel_id: ctx.public)

    for channel_id <- [voice, ctx.public] do
      delete = %G.DeleteChannelRequest{guild_id: ctx.guild_id, channel_id: channel_id}
      {:ok, _} = call(conn, @guilds, "DeleteChannel", delete, token: ctx.owner)
    end

    {:ok, %{guild: guild}} = Kitsulan.Guilds.state(ctx.guild_id)
    assert guild.system_channel_id == nil and guild.afk_channel_id == nil

    log = %G.ListAuditLogRequest{guild_id: ctx.guild_id, action: :AUDIT_ACTION_GUILD_UPDATE}
    {:ok, %{entries: [entry | _]}} = call(conn, @guilds, "ListAuditLog", log, token: ctx.owner)
    afk = Enum.find(entry.changes, &(&1.key == "afk_channel_id"))
    assert afk.old_json == "0" or afk.old_json == "null"
    assert afk.new_json == ~s("#{voice}")
  end
end
