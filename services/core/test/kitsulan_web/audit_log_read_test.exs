defmodule KitsulanWeb.AuditLogReadTest do
  @moduledoc """
  Чтение журнала действий сообщества (паритет 2.1, Р363): право, фильтры, страницы, приватные ветки.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.{AuditLog, Permissions}

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp read(conn, token, ctx, fields \\ []) do
    request = struct(%G.ListAuditLogRequest{guild_id: ctx.guild_id}, fields)
    call(conn, @guilds, "ListAuditLog", request, token: token)
  end

  defp grant_view(conn, ctx) do
    create = %G.CreateRoleRequest{
      guild_id: ctx.guild_id,
      name: "Журнал",
      permissions: Permissions.mask([:view_audit_log])
    }

    {:ok, %{role: role}} = call(conn, @guilds, "CreateRole", create, token: ctx.owner)

    grant = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      replace_roles: true,
      role_ids: [role.role_id]
    }

    {:ok, _} = call(conn, @guilds, "UpdateMember", grant, token: ctx.owner)
  end

  test "читает с правом; новые первыми, фильтры и страницы", %{conn: conn} = ctx do
    assert {:error, "permission_denied", _, _} = read(conn, ctx.user, ctx)

    AuditLog.record!(ctx.guild_id, {:rpc, ctx.owner_id}, %{
      kind: "guild.update",
      target_kind: "guild",
      target_id: ctx.guild_id,
      changes: %{"name" => ["Нора", "Нора 2"], "system_channel_id" => [0, ctx.public]}
    })

    AuditLog.record!(ctx.guild_id, {:rpc, ctx.owner_id}, %{
      kind: "member.kick",
      target_kind: "user",
      target_id: ctx.user_id,
      reason: "шумел"
    })

    AuditLog.record!(ctx.guild_id, {:rpc, ctx.owner_id}, %{
      kind: "channel.delete",
      target_kind: "channel",
      target_id: ctx.secret,
      target_name: "тайный",
      options: %{"channel_kind" => "text"}
    })

    # Новые первыми; дальше — записи подготовки мира (закрытый канал, инвайт).
    assert {:ok, %{entries: [deleted, kick, update | _], users: users}} =
             read(conn, ctx.owner, ctx)

    assert Enum.sort(Enum.map(users, & &1.user_id)) == Enum.sort([ctx.owner_id, ctx.user_id])

    assert %{action: :AUDIT_ACTION_CHANNEL_DELETE, target_name: "тайный"} = deleted
    assert deleted.options.channel_kind == :CHANNEL_KIND_TEXT
    assert %{action: :AUDIT_ACTION_MEMBER_KICK, reason: "шумел"} = kick
    assert kick.target_id == ctx.user_id

    # Snowflake больше 2^53 — строкой: JavaScript прочтёт его без потерь.
    system = Enum.find(update.changes, &(&1.key == "system_channel_id"))
    assert system.old_json == "0" and system.new_json == ~s("#{ctx.public}")

    assert {:ok, %{entries: [^kick]}} =
             read(conn, ctx.owner, ctx, action: :AUDIT_ACTION_MEMBER_KICK)

    assert {:ok, %{entries: []}} = read(conn, ctx.owner, ctx, actor_id: ctx.user_id)

    assert {:ok, %{entries: [^deleted, ^kick]}} = read(conn, ctx.owner, ctx, limit: 2)

    assert {:ok, %{entries: [^update | _]}} =
             read(conn, ctx.owner, ctx, limit: 2, before_id: kick.entry_id)
  end

  test "запись о приватной ветке — её участникам и модераторам веток", %{conn: conn} = ctx do
    grant_view(conn, ctx)

    for {name, private} <- [{"открытая", false}, {"тайная", true}] do
      AuditLog.record!(ctx.guild_id, {:rpc, ctx.owner_id}, %{
        kind: "thread.create",
        target_kind: "thread",
        target_id: Kitsulan.Snowflake.next_id(),
        target_name: name,
        options: %{"channel_id" => ctx.public, "private_thread" => private}
      })
    end

    threads = [action: :AUDIT_ACTION_THREAD_CREATE]
    assert {:ok, %{entries: [_, _]}} = read(conn, ctx.owner, ctx, threads)
    assert {:ok, %{entries: [%{target_name: "открытая"}]}} = read(conn, ctx.user, ctx, threads)

    # Скрытая не уменьшает страницу: читается дальше.
    assert {:ok, %{entries: [%{target_name: "открытая"}]}} =
             read(conn, ctx.user, ctx, threads ++ [limit: 1])
  end

  test "новое право — не у @everyone новой гильдии" do
    refute Permissions.has?(Permissions.default_everyone(), :view_audit_log)
  end
end
