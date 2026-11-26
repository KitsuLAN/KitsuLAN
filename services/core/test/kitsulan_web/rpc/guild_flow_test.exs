defmodule KitsulanWeb.Rpc.GuildFlowTest do
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.RpcHelpers

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst

  @guilds "kitsulan.guild.v1.GuildService"

  setup :put_client_ip

  # Процессы гильдий переживают тест; останавливаем, чтобы не тянуть состояние.
  setup do
    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(Guilds.Supervisor) do
        DynamicSupervisor.terminate_child(Guilds.Supervisor, pid)
      end
    end)
  end

  # Инстанс, владелец, гильдия «Игры → factorio + Голос, общий», инвайт гильдии
  # и второй пользователь, зарегистрированный по этому инвайту.
  setup %{conn: conn} do
    setup_request = %Inst.SetupInstanceRequest{
      setup_code: SetupCode.issue(),
      instance_name: "Нора",
      admin_username: "owner",
      admin_password: "пароль-владельца"
    }

    {:ok, setup} =
      call(conn, "kitsulan.instance.v1.InstanceService", "SetupInstance", setup_request)

    owner = setup.session.token

    create = %G.CreateGuildRequest{
      name: "Лисья нора",
      initial_channels: [
        %G.InitialChannel{kind: :CHANNEL_KIND_CATEGORY, name: "Игры"},
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "factorio", parent: 1},
        %G.InitialChannel{kind: :CHANNEL_KIND_VOICE, name: "Голос", parent: 1},
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "общий"}
      ]
    }

    {:ok, %{guild: guild}} = guild_call(conn, "CreateGuild", create, owner)

    invite_request = %G.CreateInviteRequest{guild_id: guild.guild_id, max_uses: 5}
    {:ok, %{invite: invite}} = guild_call(conn, "CreateInvite", invite_request, owner)

    register = %Id.RegisterRequest{
      username: "fox",
      password: "пароль-лисы",
      instance_invite: invite.code
    }

    {:ok, user} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)

    {:ok, state} = Guilds.state(guild.guild_id)

    {:ok,
     owner: owner,
     owner_id: setup.admin.user_id,
     user: user.session.token,
     user_id: user.user.user_id,
     guild_id: guild.guild_id,
     channels: Map.new(state.channels, fn {id, c} -> {c.name, id} end),
     invite: invite.code}
  end

  defp guild_call(conn, method, request, token \\ nil),
    do: call(conn, @guilds, method, request, token: token)

  defp give_role(conn, ctx, name, permissions) do
    role_request = %G.CreateRoleRequest{
      guild_id: ctx.guild_id,
      name: name,
      permissions: Permissions.mask(permissions)
    }

    {:ok, %{role: role}} = guild_call(conn, "CreateRole", role_request, ctx.owner)

    member_request = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      replace_roles: true,
      role_ids: [role.role_id]
    }

    {:ok, _} = guild_call(conn, "UpdateMember", member_request, ctx.owner)
    role
  end

  test "новая гильдия: каналы клиента в категории, @everyone открытая", ctx do
    {:ok, state} = Guilds.state(ctx.guild_id)

    assert state.channels[ctx.channels["factorio"]].parent_id == ctx.channels["Игры"]
    assert state.channels[ctx.channels["Голос"]].kind == :voice
    assert state.channels[ctx.channels["общий"]].parent_id == nil
    assert Guilds.State.everyone(state).permissions == Permissions.default_everyone()
  end

  test "регистрация по инвайту гильдии делает участником (Р28)", ctx do
    {:ok, state} = Guilds.state(ctx.guild_id)
    assert Map.has_key?(state.members, ctx.user_id)
  end

  test "без права — отказ; с ролью — можно", %{conn: conn} = ctx do
    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_TEXT,
      name: "мемы"
    }

    assert {:error, "permission_denied", _, _} =
             guild_call(conn, "CreateChannel", create, ctx.user)

    give_role(conn, ctx, "Модератор", [:manage_channels])

    assert {:ok, %{channel: %{name: "мемы"}}} =
             guild_call(conn, "CreateChannel", create, ctx.user)
  end

  test "нельзя выдать права, которых нет у себя, и тронуть свою же высшую роль",
       %{conn: conn} = ctx do
    mod = give_role(conn, ctx, "Модератор", [:manage_roles])

    admin_role = %G.CreateRoleRequest{
      guild_id: ctx.guild_id,
      name: "Админ",
      permissions: Permissions.mask([:administrator])
    }

    assert {:error, "permission_denied", _, _} =
             guild_call(conn, "CreateRole", admin_role, ctx.user)

    rename = %G.UpdateRoleRequest{guild_id: ctx.guild_id, role_id: mod.role_id, name: "Главный"}
    assert {:error, "permission_denied", _, _} = guild_call(conn, "UpdateRole", rename, ctx.user)
  end

  test "закрытая категория закрывает свои каналы, свои переопределения открывают",
       %{conn: conn} = ctx do
    deny_view = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id,
      deny: Permissions.mask([:view_channel])
    }

    close_category = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.channels["Игры"],
      overwrite: deny_view
    }

    {:ok, _} = guild_call(conn, "SetPermissionOverwrite", close_category, ctx.owner)

    invite_in = fn channel ->
      request = %G.CreateInviteRequest{guild_id: ctx.guild_id, channel_id: ctx.channels[channel]}
      guild_call(conn, "CreateInvite", request, ctx.user)
    end

    assert {:error, "permission_denied", _, _} = invite_in.("factorio")
    assert {:ok, _} = invite_in.("общий")

    open_channel = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.channels["factorio"],
      overwrite: %{deny_view | deny: 0, allow: Permissions.mask([:view_channel])}
    }

    {:ok, _} = guild_call(conn, "SetPermissionOverwrite", open_channel, ctx.owner)

    assert {:ok, _} = invite_in.("factorio")
  end

  test "бан: выходит из гильдии, вернуться по инвайту нельзя, виден в списке",
       %{conn: conn} = ctx do
    ban = %G.BanMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id, reason: "спам"}
    {:ok, _} = guild_call(conn, "BanMember", ban, ctx.owner)

    join = %G.JoinByInviteRequest{code: ctx.invite}
    assert {:error, "permission_denied", _, _} = guild_call(conn, "JoinByInvite", join, ctx.user)

    # Не участнику гильдия не видна.
    create = %G.CreateChannelRequest{guild_id: ctx.guild_id, kind: :CHANNEL_KIND_TEXT, name: "x"}
    assert {:error, "not_found", _, _} = guild_call(conn, "CreateChannel", create, ctx.user)

    {:ok, bans} =
      guild_call(conn, "ListBans", %G.ListBansRequest{guild_id: ctx.guild_id}, ctx.owner)

    assert [%{reason: "спам"} = listed] = bans.bans
    assert listed.user_id == ctx.user_id
    assert Enum.any?(bans.users, &(&1.username == "fox"))

    unban = %G.UnbanMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id}
    {:ok, _} = guild_call(conn, "UnbanMember", unban, ctx.owner)

    assert {:ok, %{guild_id: guild_id}} = guild_call(conn, "JoinByInvite", join, ctx.user)
    assert guild_id == ctx.guild_id
  end

  test "кик: владельца нельзя, участника — можно", %{conn: conn} = ctx do
    give_role(conn, ctx, "Вышибала", [:kick_members])

    kick_owner = %G.KickMemberRequest{guild_id: ctx.guild_id, user_id: ctx.owner_id}

    assert {:error, "permission_denied", _, _} =
             guild_call(conn, "KickMember", kick_owner, ctx.user)

    kick_user = %G.KickMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id}
    assert {:ok, _} = guild_call(conn, "KickMember", kick_user, ctx.owner)

    {:ok, state} = Guilds.state(ctx.guild_id)
    refute Map.has_key?(state.members, ctx.user_id)
  end

  test "выход: владельцу нельзя; выход старше вступления не применяется", %{conn: conn} = ctx do
    leave = %G.LeaveGuildRequest{guild_id: ctx.guild_id}
    assert {:error, "permission_denied", _, _} = guild_call(conn, "LeaveGuild", leave, ctx.owner)

    stale = %{leave | issued_at_ms: 1}
    assert {:ok, %{applied: false}} = guild_call(conn, "LeaveGuild", stale, ctx.user)

    fresh = %{leave | issued_at_ms: System.os_time(:millisecond)}
    assert {:ok, %{applied: true}} = guild_call(conn, "LeaveGuild", fresh, ctx.user)

    # Повтор — уже не участник, тоже успех.
    assert {:ok, %{applied: true}} = guild_call(conn, "LeaveGuild", fresh, ctx.user)
  end

  test "инвайт без сессии: вид гильдии", %{conn: conn} = ctx do
    {:ok, info} =
      guild_call(conn, "GetInvite", %G.GetInviteRequest{code: String.downcase(ctx.invite)})

    assert info.preview.guild.name == "Лисья нора"
    assert info.preview.member_count == 2
  end

  test "CreateGuild с Idempotency-Key — одна гильдия", %{conn: conn} = ctx do
    request = %G.CreateGuildRequest{name: "Вторая"}
    opts = [token: ctx.owner, headers: [{"idempotency-key", "guild-0123456789abcdef"}]]

    {:ok, first} = call(conn, @guilds, "CreateGuild", request, opts)
    {:ok, again} = call(conn, @guilds, "CreateGuild", request, opts)
    assert first.guild.guild_id == again.guild.guild_id
  end

  test "удалить гильдию может только владелец", %{conn: conn} = ctx do
    delete = %G.DeleteGuildRequest{guild_id: ctx.guild_id}

    assert {:error, "permission_denied", _, _} = guild_call(conn, "DeleteGuild", delete, ctx.user)
    assert {:ok, _} = guild_call(conn, "DeleteGuild", delete, ctx.owner)

    assert {:error, "not_found", _, _} =
             guild_call(conn, "GetInvite", %G.GetInviteRequest{code: ctx.invite})
  end
end
