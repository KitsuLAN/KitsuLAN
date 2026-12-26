defmodule KitsulanWeb.AuditTrailTest do
  @moduledoc """
  Журнал действий как проекция команд (паритет 2.1, Р363): полнота таблицы команд и записи по областям.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.{AuditTrail, Permissions}
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Thread.V1, as: T

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"
  @threads "kitsulan.thread.v1.ThreadService"

  # Публичные функции модулей команд, которые не команды: проверки, чтение для других модулей, обёртки.
  @helpers %{
    Kitsulan.Guilds.Commands => [:check_name],
    Kitsulan.Messages.Commands => [
      :communicates,
      :forum_starter,
      :join_notice,
      :people,
      :releases_channel,
      :require_channel,
      :searchable_channels,
      :searchable_windows
    ],
    Kitsulan.Threads.Commands => [
      :at,
      :due?,
      :mentioned,
      :prune,
      :retyped,
      :searchable,
      :searchable_parents,
      :sent,
      :wake,
      :writable
    ],
    Kitsulan.News.Commands => [:count_edit, :max_follows],
    Kitsulan.Guilds.Stickers => [:for_message, :image, :list, :list_for, :may_upload, :ref],
    Kitsulan.Guilds.Emojis => [
      :custom_id,
      :image,
      :list,
      :list_for,
      :max_batch,
      :may_upload,
      :own_content,
      :reaction_key,
      :ref
    ],
    Kitsulan.Guilds.Voice => [
      :admits?,
      :after_change,
      :channel?,
      :channel_of,
      :connection_limit,
      :deliver,
      :e2ee?,
      :enter,
      :event,
      :grant,
      :place,
      :reclaim,
      :states_for,
      :update,
      :view,
      :visible?,
      :voice_node
    ],
    Kitsulan.Webhooks => [:manage, :authorize, :execute, :sweep],
    Kitsulan.Guilds.AuditLog => [:action, :kinds, :kinds_for, :record!]
  }

  describe "таблица команд" do
    test "у каждой команды — решение: проекция или «не пишется»; лишних нет" do
      table = AuditTrail.commands()

      for {module, helpers} <- @helpers do
        Code.ensure_loaded!(module)

        names =
          module.__info__(:functions)
          |> Enum.map(&elem(&1, 0))
          |> Enum.uniq()
          |> Enum.reject(&(&1 in helpers or String.starts_with?(Atom.to_string(&1), "__")))

        for name <- names do
          assert Map.has_key?(table, {module, name}),
                 "#{inspect(module)}.#{name}: нет решения в AuditTrail — запись или :none"
        end
      end

      for {module, name} <- Map.keys(table) do
        Code.ensure_loaded!(module)

        assert function_exported?(module, name, 2) or
                 Enum.any?(3..7, &function_exported?(module, name, &1)),
               "в таблице лишняя команда #{inspect(module)}.#{name}"
      end
    end
  end

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp log(conn, ctx, fields \\ []) do
    request = struct(%G.ListAuditLogRequest{guild_id: ctx.guild_id}, fields)
    {:ok, %{entries: entries}} = call(conn, @guilds, "ListAuditLog", request, token: ctx.owner)
    entries
  end

  defp change(entry, key), do: Enum.find(entry.changes, &(&1.key == key))

  test "структура: сообщество, канал, переопределение, роль", %{conn: conn} = ctx do
    {:ok, _} =
      call(
        conn,
        @guilds,
        "UpdateGuild",
        %G.UpdateGuildRequest{guild_id: ctx.guild_id, name: "Нора 2"},
        token: ctx.owner
      )

    {:ok, %{channel: channel}} =
      call(
        conn,
        @guilds,
        "CreateChannel",
        %G.CreateChannelRequest{guild_id: ctx.guild_id, kind: :CHANNEL_KIND_TEXT, name: "новый"},
        token: ctx.owner
      )

    {:ok, %{role: role}} =
      call(
        conn,
        @guilds,
        "CreateRole",
        %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "Стража"},
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @guilds,
        "SetPermissionOverwrite",
        %G.SetPermissionOverwriteRequest{
          guild_id: ctx.guild_id,
          channel_id: channel.channel_id,
          overwrite: %G.PermissionOverwrite{
            target: :OVERWRITE_TARGET_ROLE,
            target_id: role.role_id,
            allow: Permissions.mask([:send_messages])
          }
        },
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @guilds,
        "UpdateRole",
        %G.UpdateRoleRequest{
          guild_id: ctx.guild_id,
          role_id: role.role_id,
          permissions: Permissions.mask([:manage_messages])
        },
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @guilds,
        "DeleteChannel",
        %G.DeleteChannelRequest{guild_id: ctx.guild_id, channel_id: channel.channel_id},
        token: ctx.owner
      )

    # Новые первыми; дальше — записи подготовки мира (инвайт, закрытый канал).
    [deleted, role_update, overwrite, role_create, created, guild | _] = log(conn, ctx)

    assert %{action: :AUDIT_ACTION_GUILD_UPDATE} = guild
    assert %{old_json: ~s("Нора"), new_json: ~s("Нора 2")} = change(guild, "name")
    assert guild.actor_id == ctx.owner_id

    assert %{action: :AUDIT_ACTION_CHANNEL_CREATE, target_name: "новый"} = created
    assert created.options.channel_kind == :CHANNEL_KIND_TEXT
    assert %{action: :AUDIT_ACTION_ROLE_CREATE, target_name: "Стража"} = role_create

    assert %{action: :AUDIT_ACTION_CHANNEL_OVERWRITE_CREATE, target_name: "новый"} = overwrite
    assert overwrite.options.overwrite_target == :OVERWRITE_TARGET_ROLE
    assert overwrite.options.role_name == "Стража"

    assert %{action: :AUDIT_ACTION_ROLE_UPDATE} = role_update

    assert change(role_update, "permissions").new_json ==
             Integer.to_string(Permissions.mask([:manage_messages]))

    # Канала больше нет — имя в записи осталось.
    assert %{action: :AUDIT_ACTION_CHANNEL_DELETE, target_name: "новый"} = deleted
    assert %{old_json: ~s("новый"), new_json: ""} = change(deleted, "name")
  end

  test "участники: исключение с причиной, тайм-аут, роли, бан с удалением, снятие бана",
       %{conn: conn} = ctx do
    {:ok, %{role: role}} =
      call(
        conn,
        @guilds,
        "CreateRole",
        %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "Гость"},
        token: ctx.owner
      )

    until = System.os_time(:millisecond) + 60_000

    {:ok, _} =
      call(
        conn,
        @guilds,
        "UpdateMember",
        %G.UpdateMemberRequest{
          guild_id: ctx.guild_id,
          user_id: ctx.user_id,
          timeout_until_ms: until,
          timeout_reason: "остынь"
        },
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @guilds,
        "UpdateMember",
        %G.UpdateMemberRequest{
          guild_id: ctx.guild_id,
          user_id: ctx.user_id,
          replace_roles: true,
          role_ids: [role.role_id]
        },
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @guilds,
        "KickMember",
        %G.KickMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id, reason: "шумел"},
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @guilds,
        "BanMember",
        %G.BanMemberRequest{
          guild_id: ctx.guild_id,
          user_id: ctx.user_id,
          reason: "снова",
          duration_s: 3600,
          delete_message_s: 3600
        },
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @guilds,
        "UnbanMember",
        %G.UnbanMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id},
        token: ctx.owner
      )

    [unban, ban, kick, roles, timeout | _] = log(conn, ctx)

    assert %{action: :AUDIT_ACTION_MEMBER_UPDATE, reason: "остынь"} = timeout
    assert change(timeout, "timeout_until_ms").new_json == Integer.to_string(until)
    assert timeout.target_id == ctx.user_id

    assert %{action: :AUDIT_ACTION_MEMBER_ROLE_UPDATE} = roles
    assert change(roles, "role_ids").new_json == ~s(["#{role.role_id}"])

    assert %{action: :AUDIT_ACTION_MEMBER_KICK, reason: "шумел"} = kick
    assert %{action: :AUDIT_ACTION_MEMBER_BAN_ADD, reason: "снова"} = ban
    assert ban.options.delete_message_s == 3600
    assert change(ban, "expires_at_ms").new_json != ""
    assert %{action: :AUDIT_ACTION_MEMBER_BAN_REMOVE} = unban
  end

  test "очистка канала фиксирует фактическое число удалённых сообщений", %{conn: conn} = ctx do
    for token <- [ctx.user, ctx.owner], do: say(conn, token, ctx.public, "удалить")
    req = %M.ClearChannelMessagesRequest{channel_id: ctx.public, range: {:latest, 10}}

    assert {:ok, %{deleted_count: 2}} =
             call(conn, @messages, "ClearChannelMessages", req, token: ctx.owner)

    [entry | _] = log(conn, ctx)
    assert entry.action == :AUDIT_ACTION_MESSAGE_BULK_DELETE
    assert entry.options.channel_id == ctx.public
    assert entry.options.count == 2

    assert {:ok, %{deleted_count: 0}} =
             call(conn, @messages, "ClearChannelMessages", req, token: ctx.owner)

    assert hd(log(conn, ctx)) == entry
  end

  test "сообщения: чужое удалил модератор, своё — нет; удаление при бане; закреп",
       %{conn: conn} = ctx do
    %{message: theirs} = say(conn, ctx.user, ctx.public, "чужое")
    %{message: mine} = say(conn, ctx.owner, ctx.public, "своё")

    for id <- [theirs.message_id, mine.message_id] do
      {:ok, _} =
        call(
          conn,
          @messages,
          "DeleteMessages",
          %M.DeleteMessagesRequest{channel_id: ctx.public, message_ids: [id]},
          token: ctx.owner
        )
    end

    %{message: pinned} = say(conn, ctx.user, ctx.public, "в закреп")

    {:ok, _} =
      call(
        conn,
        @messages,
        "PinMessage",
        %M.PinMessageRequest{channel_id: ctx.public, message_id: pinned.message_id},
        token: ctx.owner
      )

    say(conn, ctx.user, ctx.public, "перед баном")

    {:ok, _} =
      call(
        conn,
        @guilds,
        "BanMember",
        %G.BanMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id, delete_message_s: 600},
        token: ctx.owner
      )

    Kitsulan.Messages.Purges.drain()

    [purge, _ban, pin, delete | _] = log(conn, ctx)

    assert %{action: :AUDIT_ACTION_MESSAGE_DELETE} = delete
    assert delete.target_id == ctx.user_id
    assert delete.options.count == 1 and delete.options.channel_id == ctx.public

    assert %{action: :AUDIT_ACTION_MESSAGE_PIN} = pin
    assert pin.target_id == ctx.user_id and pin.options.message_id == pinned.message_id

    assert %{action: :AUDIT_ACTION_MESSAGE_BULK_DELETE, target_name: "общий"} = purge
    assert purge.actor_id == ctx.owner_id
    assert purge.options.count == 2
  end

  test "ветки и инвайты; отказ команды не пишет ничего", %{conn: conn} = ctx do
    {:ok, %{thread: thread}} =
      call(
        conn,
        @threads,
        "CreateThread",
        %T.CreateThreadRequest{
          channel_id: ctx.public,
          name: "тайная",
          kind: :THREAD_KIND_PRIVATE
        },
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @threads,
        "UpdateThread",
        %T.UpdateThreadRequest{thread_id: thread.thread_id, name: "открытая тайна"},
        token: ctx.owner
      )

    {:ok, _} =
      call(conn, @threads, "DeleteThread", %T.DeleteThreadRequest{thread_id: thread.thread_id},
        token: ctx.owner
      )

    {:ok, %{invite: invite}} =
      call(
        conn,
        @guilds,
        "CreateInvite",
        %G.CreateInviteRequest{guild_id: ctx.guild_id, max_uses: 5, temporary: true},
        token: ctx.owner
      )

    {:ok, _} =
      call(conn, @guilds, "RevokeInvite", %G.RevokeInviteRequest{code: invite.code},
        token: ctx.owner
      )

    # Отказ (без права) — ни команды, ни записи.
    assert {:error, "permission_denied", _, _} =
             call(
               conn,
               @guilds,
               "KickMember",
               %G.KickMemberRequest{guild_id: ctx.guild_id, user_id: ctx.owner_id, reason: "нет"},
               token: ctx.user
             )

    [revoked, invited, deleted, updated, created | _] = log(conn, ctx)

    assert %{action: :AUDIT_ACTION_THREAD_CREATE, target_name: "тайная"} = created
    assert created.options.private_thread and created.options.channel_id == ctx.public
    assert %{old_json: ~s("тайная"), new_json: ~s("открытая тайна")} = change(updated, "name")
    assert %{action: :AUDIT_ACTION_THREAD_DELETE, target_name: "открытая тайна"} = deleted

    assert %{action: :AUDIT_ACTION_INVITE_CREATE} = invited
    assert invited.options.invite_code == invite.code
    assert invited.options.temporary and invited.options.max_uses == 5
    assert %{action: :AUDIT_ACTION_INVITE_DELETE} = revoked
    assert revoked.options.invite_code == invite.code
  end
end
