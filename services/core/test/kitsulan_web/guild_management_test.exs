defmodule KitsulanWeb.GuildManagementTest do
  @moduledoc """
  Ш5.2в, часть 3: передача владения (Р78), канал сразу с правами,
  переопределения целиком, атомарные перестановки каналов и ролей, список и
  отзыв инвайтов.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds
  alias Kitsulan.Guilds.Permissions
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp guild_call(conn, method, request, token),
    do: call(conn, @guilds, method, request, token: token)

  defp event(client, kind, timeout \\ 2_000) do
    case Client.recv_until(
           client,
           &match?(%GW.ServerFrame{kind: {:event, %{kind: {^kind, _}}}}, &1),
           timeout
         ) do
      {client, %GW.ServerFrame{kind: {:event, %{kind: {^kind, e}}}}} -> {client, e}
      {client, :timeout} -> {client, :timeout}
    end
  end

  defp grant(conn, ctx, name, permissions) do
    create = %G.CreateRoleRequest{
      guild_id: ctx.guild_id,
      name: name,
      permissions: Permissions.mask(permissions)
    }

    {:ok, %{role: role}} = guild_call(conn, "CreateRole", create, ctx.owner)

    give = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      replace_roles: true,
      role_ids: [role.role_id]
    }

    {:ok, _} = guild_call(conn, "UpdateMember", give, ctx.owner)
    role
  end

  defp channel_order(guild_id) do
    {:ok, state} = Guilds.state(guild_id)

    state.channels
    |> Map.values()
    |> Enum.sort_by(&{&1.parent_id || 0, &1.position})
    |> Enum.map(&{&1.name, &1.parent_id, &1.position})
  end

  test "передача владения: только владельцу, с паролем, событие всем",
       %{conn: conn, port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)
    transfer = %G.TransferOwnershipRequest{guild_id: ctx.guild_id, user_id: ctx.user_id}

    assert {:error, "permission_denied", %{field_violations: [%{field: "password"}]}, _} =
             guild_call(conn, "TransferOwnership", %{transfer | password: "не тот"}, ctx.owner)

    assert {:error, "permission_denied", _, _} =
             guild_call(
               conn,
               "TransferOwnership",
               %{transfer | user_id: ctx.owner_id, password: "пароль-лисы"},
               ctx.user
             )

    assert {:error, "not_found", _, _} =
             guild_call(
               conn,
               "TransferOwnership",
               %{transfer | user_id: 42, password: "пароль-владельца"},
               ctx.owner
             )

    {:ok, %{guild: guild}} =
      guild_call(conn, "TransferOwnership", %{transfer | password: "пароль-владельца"}, ctx.owner)

    assert guild.owner_id == ctx.user_id
    {_fox, %{guild: seen}} = event(fox, :guild_updated)
    assert seen.owner_id == ctx.user_id

    # Прежний владелец — обычный участник: гильдию удалить уже не может.
    assert {:error, "permission_denied", _, _} =
             guild_call(
               conn,
               "DeleteGuild",
               %G.DeleteGuildRequest{guild_id: ctx.guild_id},
               ctx.owner
             )
  end

  test "канал сразу закрытым: не видевший его участник не получает события",
       %{conn: conn, port: port} =
         ctx do
    {fox, _, _} = sync(port, ctx.user)

    hidden = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id,
      deny: Permissions.mask([:view_channel])
    }

    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_TEXT,
      name: "штаб",
      topic: "только свои",
      nsfw: true,
      slowmode_ms: 5_000,
      overwrites: [hidden]
    }

    {:ok, %{channel: channel}} = guild_call(conn, "CreateChannel", create, ctx.owner)

    assert {channel.topic, channel.nsfw, channel.slowmode_ms, channel.overwrites} ==
             {"только свои", true, 5_000, [hidden]}

    assert {_fox, :timeout} = event(fox, :channel_created, 300)

    assert {:error, "invalid_argument", %{field_violations: [%{field: "nsfw"}]}, _} =
             guild_call(
               conn,
               "CreateChannel",
               %G.CreateChannelRequest{
                 guild_id: ctx.guild_id,
                 kind: :CHANNEL_KIND_CATEGORY,
                 name: "папка",
                 nsfw: true
               },
               ctx.owner
             )

    # Права в канале ставит только `manage_roles`.
    grant(conn, ctx, "каналы", [:manage_channels])

    assert {:error, "permission_denied", _, _} =
             guild_call(
               conn,
               "CreateChannel",
               %{create | name: "ещё", overwrites: [hidden]},
               ctx.user
             )
  end

  test "переопределения целиком; пусто — снова наследует категорию", %{conn: conn} = ctx do
    {:ok, %{channel: before}} =
      guild_call(
        conn,
        "ReplacePermissionOverwrites",
        %G.ReplacePermissionOverwritesRequest{guild_id: ctx.guild_id, channel_id: ctx.public},
        ctx.owner
      )

    assert before.overwrites == []

    mute = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_MEMBER,
      target_id: ctx.user_id,
      deny: Permissions.mask([:send_messages, :mention_everyone])
    }

    {:ok, %{channel: channel}} =
      guild_call(
        conn,
        "ReplacePermissionOverwrites",
        %G.ReplacePermissionOverwritesRequest{
          guild_id: ctx.guild_id,
          channel_id: ctx.public,
          overwrites: [mute]
        },
        ctx.owner
      )

    assert channel.overwrites == [mute]

    # Без `mention_everyone` у себя нельзя снять и чужой запрет на него.
    grant(conn, ctx, "права", [:manage_roles, :view_channel])

    assert {:error, "permission_denied", _, _} =
             guild_call(
               conn,
               "ReplacePermissionOverwrites",
               %G.ReplacePermissionOverwritesRequest{
                 guild_id: ctx.guild_id,
                 channel_id: ctx.public
               },
               ctx.user
             )

    assert {:error, "invalid_argument", %{field_violations: [%{field: "overwrites"}]}, _} =
             guild_call(
               conn,
               "ReplacePermissionOverwrites",
               %G.ReplacePermissionOverwritesRequest{
                 guild_id: ctx.guild_id,
                 channel_id: ctx.public,
                 overwrites: [mute, mute]
               },
               ctx.owner
             )
  end

  test "перестановка каналов: одной записью, нетронутые сохраняют порядок", %{conn: conn} = ctx do
    create = fn kind, name, parent ->
      request = %G.CreateChannelRequest{
        guild_id: ctx.guild_id,
        kind: kind,
        name: name,
        parent_id: parent
      }

      {:ok, %{channel: c}} = guild_call(conn, "CreateChannel", request, ctx.owner)
      c.channel_id
    end

    category = create.(:CHANNEL_KIND_CATEGORY, "папка", 0)
    a = create.(:CHANNEL_KIND_TEXT, "а", category)
    b = create.(:CHANNEL_KIND_TEXT, "б", category)
    c = create.(:CHANNEL_KIND_TEXT, "в", category)

    # «б» — первым, «общий» — в папку после «а». «в» не перечислен — остаётся последним.
    {:ok, %{channels: changed}} =
      guild_call(
        conn,
        "ReorderChannels",
        %G.ReorderChannelsRequest{
          guild_id: ctx.guild_id,
          placements: [
            %G.ChannelPlacement{channel_id: b, parent_id: category},
            %G.ChannelPlacement{channel_id: ctx.public, parent_id: category, after_id: a}
          ]
        },
        ctx.owner
      )

    assert ctx.public in Enum.map(changed, & &1.channel_id)
    in_folder = for {name, ^category, _} <- channel_order(ctx.guild_id), do: name
    assert in_folder == ["б", "а", "общий", "в"]

    before = channel_order(ctx.guild_id)

    # Сосед из другого родителя — не применяется ничего.
    assert {:error, "invalid_argument", %{field_violations: [%{field: "placements.after_id"}]}, _} =
             guild_call(
               conn,
               "ReorderChannels",
               %G.ReorderChannelsRequest{
                 guild_id: ctx.guild_id,
                 placements: [
                   %G.ChannelPlacement{channel_id: c, parent_id: 0},
                   %G.ChannelPlacement{channel_id: a, parent_id: 0, after_id: b}
                 ]
               },
               ctx.owner
             )

    assert channel_order(ctx.guild_id) == before

    assert {:error, "permission_denied", _, _} =
             guild_call(
               conn,
               "ReorderChannels",
               %G.ReorderChannelsRequest{
                 guild_id: ctx.guild_id,
                 placements: [%G.ChannelPlacement{channel_id: c, parent_id: category}]
               },
               ctx.user
             )
  end

  test "порядок групп не меняет старшинство, проверяется целиком и попадает в журнал",
       %{conn: conn} = ctx do
    guild = ctx.guild_id

    set = fn token, pairs ->
      positions =
        for {id, pos} <- pairs, do: %G.RoleHoistPosition{role_id: id, hoist_position: pos}

      guild_call(
        conn,
        "SetRoleHoistPositions",
        %G.SetRoleHoistPositionsRequest{guild_id: guild, positions: positions},
        token
      )
    end

    reset = fn token ->
      guild_call(
        conn,
        "ResetRoleHoistPositions",
        %G.ResetRoleHoistPositionsRequest{guild_id: guild},
        token
      )
    end

    create = fn name ->
      {:ok, %{role: role}} =
        guild_call(
          conn,
          "CreateRole",
          %G.CreateRoleRequest{guild_id: guild, name: name},
          ctx.owner
        )

      assert is_nil(role.hoist_position)
      role.role_id
    end

    high = create.("верх")
    assert {:error, "permission_denied", _, _} = set.(ctx.user, [{high, 1}])
    assert {:error, "permission_denied", _, _} = reset.(ctx.user)
    mod = grant(conn, ctx, "модераторы", [:manage_roles]).role_id
    low = create.("низ")
    {:ok, before} = Guilds.state(guild)

    for id <- [mod, high] do
      assert {:error, "permission_denied", _, _} = set.(ctx.user, [{low, 2}, {id, 1}])
    end

    for pairs <- [[{guild, 1}], [{low, 1}, {low, 2}], [{low, 0}], [{low, 251}]] do
      assert {:error, "invalid_argument", _, _} = set.(ctx.owner, pairs)
    end

    {:ok, unchanged} = Guilds.state(guild)
    assert unchanged.roles == before.roles
    assert {:ok, %{roles: [%{hoist_position: 2}]}} = set.(ctx.user, [{low, 2}])
    assert {:ok, %{roles: []}} = set.(ctx.user, [{low, 2}])
    assert {:ok, %{roles: [%{hoist_position: 1}]}} = set.(ctx.owner, [{high, 1}])
    {:ok, after_set} = Guilds.state(guild)

    for {id, role} <- before.roles do
      assert after_set.roles[id].position == role.position
      assert after_set.roles[id].permissions == role.permissions
    end

    {:ok, %{entries: [first, second | _]}} =
      guild_call(conn, "ListAuditLog", %G.ListAuditLogRequest{guild_id: guild}, ctx.owner)

    for {entry, value} <- [{first, "1"}, {second, "2"}] do
      assert entry.action == :AUDIT_ACTION_ROLE_UPDATE
      assert [%{key: "hoist_position", new_json: ^value}] = entry.changes
    end

    {:ok, %{roles: reset_roles}} = reset.(ctx.user)
    assert length(reset_roles) == 2
    assert Enum.all?(reset_roles, &is_nil(&1.hoist_position))
    assert {:ok, %{roles: []}} = reset.(ctx.owner)
  end

  test "отдельная позиция роли сохраняется при смене выделения, ноль её сбрасывает",
       %{conn: conn} = ctx do
    id = grant(conn, ctx, "группа", []).role_id

    update = fn attrs ->
      request = struct(%G.UpdateRoleRequest{guild_id: ctx.guild_id, role_id: id}, attrs)
      guild_call(conn, "UpdateRole", request, ctx.owner)
    end

    assert {:ok, %{role: %{hoist_position: 5}}} = update.(hoist_position: 5)
    assert {:ok, %{role: %{hoist_position: 5}}} = update.(hoist: true)
    assert {:error, "invalid_argument", _, _} = update.(hoist_position: 251)
    assert {:ok, %{role: %{hoist_position: nil}}} = update.(hoist_position: 0)
  end

  test "перестановка ролей: на свои же места, выше своей — нельзя", %{conn: conn} = ctx do
    role = fn name ->
      request = %G.CreateRoleRequest{guild_id: ctx.guild_id, name: name}
      {:ok, %{role: r}} = guild_call(conn, "CreateRole", request, ctx.owner)
      r.role_id
    end

    # Новая роль встаёт снизу, над @everyone: снизу вверх — низ, середина, модераторы, верх.
    top = role.("верх")
    moderator = grant(conn, ctx, "модераторы", [:manage_roles]).role_id
    mid = role.("середина")
    low = role.("низ")

    positions = fn ->
      {:ok, state} = Guilds.state(ctx.guild_id)
      Map.new(state.roles, fn {id, r} -> {id, r.position} end)
    end

    p = positions.()

    {:ok, %{roles: changed}} =
      guild_call(
        conn,
        "ReorderRoles",
        %G.ReorderRolesRequest{guild_id: ctx.guild_id, role_ids: [mid, low]},
        ctx.user
      )

    assert length(changed) == 2
    after_swap = positions.()
    assert {after_swap[mid], after_swap[low]} == {p[low], p[mid]}
    assert after_swap[top] == p[top] and after_swap[moderator] == p[moderator]

    # Роль выше своей не двигает — и ничего не меняется.
    assert {:error, "permission_denied", _, _} =
             guild_call(
               conn,
               "ReorderRoles",
               %G.ReorderRolesRequest{guild_id: ctx.guild_id, role_ids: [top, low]},
               ctx.user
             )

    assert positions.() == after_swap

    assert {:error, "invalid_argument", _, _} =
             guild_call(
               conn,
               "ReorderRoles",
               %G.ReorderRolesRequest{guild_id: ctx.guild_id, role_ids: [ctx.guild_id]},
               ctx.owner
             )
  end

  test "инвайты: превью с автором и видом канала, список по правам, отзыв", %{conn: conn} = ctx do
    {:ok, %{invite: mine}} =
      guild_call(
        conn,
        "CreateInvite",
        %G.CreateInviteRequest{guild_id: ctx.guild_id, channel_id: ctx.public},
        ctx.user
      )

    {:ok, %{invite: owners}} =
      guild_call(conn, "CreateInvite", %G.CreateInviteRequest{guild_id: ctx.guild_id}, ctx.owner)

    assert mine.created_at_ms > 0

    {:ok, preview} = call(conn, @guilds, "GetInvite", %G.GetInviteRequest{code: mine.code})
    assert preview.inviter.user_id == ctx.user_id
    assert preview.preview.channel_kind == :CHANNEL_KIND_TEXT

    {:ok, %{invites: all, users: users}} =
      guild_call(conn, "ListInvites", %G.ListInvitesRequest{guild_id: ctx.guild_id}, ctx.owner)

    # Третий — инвайт, по которому вступил участник мира теста.
    assert Enum.take(Enum.map(all, & &1.code), 2) == [owners.code, mine.code]
    assert Enum.sort(Enum.map(users, & &1.user_id)) == Enum.sort([ctx.owner_id, ctx.user_id])

    {:ok, %{invites: in_channel}} =
      guild_call(
        conn,
        "ListInvites",
        %G.ListInvitesRequest{guild_id: ctx.guild_id, channel_id: ctx.public},
        ctx.owner
      )

    assert Enum.map(in_channel, & &1.code) == [mine.code]

    assert {:error, "permission_denied", _, _} =
             guild_call(
               conn,
               "ListInvites",
               %G.ListInvitesRequest{guild_id: ctx.guild_id},
               ctx.user
             )

    # Свой отзывает сам, чужой — нельзя.
    assert {:error, "permission_denied", _, _} =
             guild_call(conn, "RevokeInvite", %G.RevokeInviteRequest{code: owners.code}, ctx.user)

    {:ok, _} = guild_call(conn, "RevokeInvite", %G.RevokeInviteRequest{code: mine.code}, ctx.user)

    assert {:error, "not_found", _, _} =
             call(conn, @guilds, "GetInvite", %G.GetInviteRequest{code: mine.code})

    assert {:error, "not_found", _, _} =
             guild_call(conn, "RevokeInvite", %G.RevokeInviteRequest{code: mine.code}, ctx.owner)
  end
end
