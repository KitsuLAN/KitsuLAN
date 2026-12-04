defmodule KitsulanWeb.MemberTimeoutTest do
  @moduledoc """
  Тайм-аут участника (паритет 2.2, Р362): кто ставит, что он закрывает, держится после выхода, снимается
  и истекает.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.{Expiry, Permissions, Timeouts}
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Repo

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp in_ms(ms), do: System.os_time(:millisecond) + ms

  defp timeout(conn, token, ctx, user_id, until, reason \\ "") do
    request = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: user_id,
      timeout_until_ms: until,
      timeout_reason: reason
    }

    call(conn, @guilds, "UpdateMember", request, token: token)
  end

  defp member(ctx, user_id) do
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    state.members[user_id]
  end

  defp send_message(conn, token, channel_id, content) do
    call(
      conn,
      @messages,
      "SendMessage",
      %M.SendMessageRequest{channel_id: channel_id, content: content},
      token: token
    )
  end

  test "тайм-аут закрывает общение, но не чтение; снятие возвращает", %{conn: conn} = ctx do
    %{message: mine} = say(conn, ctx.user, ctx.public, "до тайм-аута")
    until = in_ms(60 * 60 * 1000)

    assert {:ok, %{member: %{timeout_until_ms: ^until}}} =
             timeout(conn, ctx.owner, ctx, ctx.user_id, until, "спам")

    assert Repo.one(from t in Timeouts, select: t.reason) == "спам"

    assert {:error, "permission_denied", %{reason: :ERROR_REASON_TIMED_OUT}, _} =
             send_message(conn, ctx.user, ctx.public, "молчу?")

    edit = %M.EditMessageRequest{
      channel_id: ctx.public,
      message_id: mine.message_id,
      content: "правка"
    }

    assert {:error, "permission_denied", %{reason: :ERROR_REASON_TIMED_OUT}, _} =
             call(conn, @messages, "EditMessage", edit, token: ctx.user)

    reaction = %M.AddReactionRequest{
      channel_id: ctx.public,
      message_id: mine.message_id,
      emoji: "👍"
    }

    assert {:error, "permission_denied", %{reason: :ERROR_REASON_TIMED_OUT}, _} =
             call(conn, @messages, "AddReaction", reaction, token: ctx.user)

    nick = %G.UpdateMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id, nickname: "тихий"}

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "UpdateMember", nick, token: ctx.user)

    assert {:ok, %{messages: [_ | _]}} =
             call(conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: ctx.public},
               token: ctx.user
             )

    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    mask = Permissions.in_channel(state, ctx.user_id, ctx.public)
    assert Permissions.has?(mask, :view_channel) and Permissions.has?(mask, :read_history)
    refute Permissions.has?(mask, :connect)

    explain = %G.ExplainPermissionsRequest{guild_id: ctx.guild_id, channel_id: ctx.public}

    {:ok, %{permissions: verdicts}} =
      call(conn, @guilds, "ExplainPermissions", explain, token: ctx.user)

    assert %{allowed: false, source: :PERMISSION_SOURCE_TIMED_OUT} =
             Enum.find(verdicts, &(&1.permission == :PERMISSION_SEND_MESSAGES))

    assert {:ok, %{member: %{timeout_until_ms: 0}}} =
             timeout(conn, ctx.owner, ctx, ctx.user_id, 0)

    refute Repo.exists?(Timeouts)
    assert {:ok, _} = send_message(conn, ctx.user, ctx.public, "снова говорю")
  end

  test "кто ставит: с правом, выше по ролям; не себе, не владельцу, не администратору; до 365 дней",
       %{conn: conn} = ctx do
    until = in_ms(60_000)

    assert {:error, "permission_denied", _, _} = timeout(conn, ctx.user, ctx, ctx.owner_id, until)

    assert {:error, "permission_denied", _, _} =
             timeout(conn, ctx.owner, ctx, ctx.owner_id, until)

    assert {:error, "invalid_argument", _, _} =
             timeout(conn, ctx.owner, ctx, ctx.user_id, in_ms(Timeouts.max_ms() + 60_000))

    create = %G.CreateRoleRequest{
      guild_id: ctx.guild_id,
      name: "Админы",
      permissions: Permissions.mask([:administrator])
    }

    {:ok, %{role: admin}} = call(conn, @guilds, "CreateRole", create, token: ctx.owner)

    grant = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      replace_roles: true,
      role_ids: [admin.role_id]
    }

    {:ok, _} = call(conn, @guilds, "UpdateMember", grant, token: ctx.owner)
    assert {:error, "permission_denied", _, _} = timeout(conn, ctx.owner, ctx, ctx.user_id, until)

    # Новое право (Р361): у @everyone новой гильдии его нет.
    refute Permissions.has?(Permissions.default_everyone(), :moderate_members)
  end

  test "тайм-аут держится после выхода и возвращения", %{conn: conn} = ctx do
    until = in_ms(60 * 60 * 1000)
    {:ok, _} = timeout(conn, ctx.owner, ctx, ctx.user_id, until)

    {:ok, _} =
      call(conn, @guilds, "LeaveGuild", %G.LeaveGuildRequest{guild_id: ctx.guild_id},
        token: ctx.user
      )

    assert member(ctx, ctx.user_id) == nil

    {:ok, %{invite: invite}} =
      call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    {:ok, _} =
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
        token: ctx.user
      )

    assert member(ctx, ctx.user_id).timeout_until_ms == until

    assert {:error, "permission_denied", %{reason: :ERROR_REASON_TIMED_OUT}, _} =
             send_message(conn, ctx.user, ctx.public, "вернулся")
  end

  test "истёкший тайм-аут не действует; проход убирает его и сообщает", %{conn: conn} = ctx do
    {:ok, _} = timeout(conn, ctx.owner, ctx, ctx.user_id, in_ms(300))
    Process.sleep(400)

    assert {:ok, _} = send_message(conn, ctx.user, ctx.public, "срок вышел")
    assert Expiry.sweep() == 1
    refute Repo.exists?(Timeouts)
    assert member(ctx, ctx.user_id).timeout_until_ms == 0
    assert Expiry.sweep() == 0
  end
end
