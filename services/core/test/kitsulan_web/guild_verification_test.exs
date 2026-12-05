defmodule KitsulanWeb.GuildVerificationTest do
  @moduledoc """
  Уровень проверки сообщества (паритет 2.3, Р364): кто без ролей может писать — по возрасту учётной записи и
  участия, как у Fluxer.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.Verification
  alias Kitsulan.Message.V1, as: M

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp level(conn, ctx, level) do
    request = %G.UpdateGuildRequest{guild_id: ctx.guild_id, verification_level: level}
    call(conn, @guilds, "UpdateGuild", request, token: ctx.owner)
  end

  defp send_message(conn, token, channel_id) do
    request = %M.SendMessageRequest{channel_id: channel_id, content: "привет"}
    call(conn, @messages, "SendMessage", request, token: token)
  end

  defp give_role(conn, ctx) do
    create = %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "свои"}
    {:ok, %{role: role}} = call(conn, @guilds, "CreateRole", create, token: ctx.owner)

    give = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      replace_roles: true,
      role_ids: [role.role_id]
    }

    {:ok, _} = call(conn, @guilds, "UpdateMember", give, token: ctx.owner)
  end

  test "средний — новой учётной записи писать нельзя; владельцу и участнику с ролью — можно",
       %{conn: conn} = ctx do
    assert {:ok, %{guild: %{verification_level: :VERIFICATION_LEVEL_LOW}}} =
             level(conn, ctx, :VERIFICATION_LEVEL_LOW)

    assert {:ok, _} = send_message(conn, ctx.user, ctx.public)

    {:ok, _} = level(conn, ctx, :VERIFICATION_LEVEL_MEDIUM)

    assert {:error, "permission_denied", %{reason: :ERROR_REASON_ACCOUNT_TOO_NEW}, _} =
             send_message(conn, ctx.user, ctx.public)

    assert {:ok, _} = send_message(conn, ctx.owner, ctx.public)

    give_role(conn, ctx)
    assert {:ok, _} = send_message(conn, ctx.user, ctx.public)
  end

  test "высокий — и в сообществе не меньше 10 минут", %{conn: conn} = ctx do
    {:ok, %{guild: %{verification_level: :VERIFICATION_LEVEL_HIGH}}} =
      level(conn, ctx, :VERIFICATION_LEVEL_HIGH)

    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    now = System.os_time(:millisecond)

    assert {:error, %{reason: :account_too_new}} = Verification.check(state, ctx.user_id, now)

    assert {:error, %{reason: :membership_too_new}} =
             Verification.check(state, ctx.user_id, now + 6 * 60_000)

    assert :ok = Verification.check(state, ctx.user_id, now + 11 * 60_000)

    # Средний уровень о возрасте участия не спрашивает.
    {:ok, _} = level(conn, ctx, :VERIFICATION_LEVEL_MEDIUM)
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    assert :ok = Verification.check(state, ctx.user_id, now + 6 * 60_000)
  end

  test "уровень меняет тот, у кого право; неизвестный — отказ; смена — в журнале",
       %{conn: conn} = ctx do
    assert {:error, "invalid_argument", _, _} = level(conn, ctx, :VERIFICATION_LEVEL_UNSPECIFIED)

    request = %G.UpdateGuildRequest{
      guild_id: ctx.guild_id,
      verification_level: :VERIFICATION_LEVEL_HIGH
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "UpdateGuild", request, token: ctx.user)

    {:ok, _} = level(conn, ctx, :VERIFICATION_LEVEL_MEDIUM)

    log = %G.ListAuditLogRequest{guild_id: ctx.guild_id, action: :AUDIT_ACTION_GUILD_UPDATE}
    {:ok, %{entries: [entry | _]}} = call(conn, @guilds, "ListAuditLog", log, token: ctx.owner)
    change = Enum.find(entry.changes, &(&1.key == "verification_level"))
    assert {change.old_json, change.new_json} == {~s("none"), ~s("medium")}
  end
end
