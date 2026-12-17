defmodule KitsulanWeb.MessageInboxTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Instance.V1, as: I
  alias Kitsulan.{Repo, Messages.Inbox}
  @guilds "kitsulan.guild.v1.GuildService"
  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp rpc(ctx, method, request),
    do: call(ctx.conn, "kitsulan.message.v1.MessageService", method, request, token: ctx.user)

  defp save(ctx, id),
    do:
      rpc(ctx, "SetBookmark", %M.SetBookmarkRequest{
        channel_id: ctx.public,
        message_id: id,
        saved: true
      })

  defp send_id(ctx, text), do: say(ctx.conn, ctx.owner, ctx.public, text).message.message_id
  defp bookmarks(ctx), do: rpc(ctx, "GetBookmarks", %M.GetBookmarksRequest{})

  defp mentions(ctx, opts \\ []) do
    {:ok, page} = rpc(ctx, "GetRecentMentions", struct!(M.GetRecentMentionsRequest, opts))
    Enum.map(page.entries, & &1.message.message_id)
  end

  test "ответ упоминает только автора исходного сообщения по выбору отправителя", ctx do
    original = say(ctx.conn, ctx.user, ctx.public, "Вопрос").message.message_id
    own = send_id(ctx, "Другое")

    reply = fn id, enabled, text ->
      request = %M.SendMessageRequest{
        channel_id: ctx.public,
        content: text,
        reply_to_id: id,
        mention_reply_author: enabled
      }

      {:ok, %{message: message}} = rpc(%{ctx | user: ctx.owner}, "SendMessage", request)
      message
    end

    assert reply.(original, false, "Тихо").mention_user_ids == []
    assert reply.(own, true, "Себе").mention_user_ids == []
    assert reply.(0, true, "Не ответ").mention_user_ids == []
    assert mentions(ctx) == []
    ping = reply.(original, true, "Ответ")
    assert ping.mention_user_ids == [ctx.user_id]
    assert mentions(ctx) == [ping.message_id]
    explicit = "<@#{ctx.user_id}>"
    both = reply.(original, true, explicit)
    assert both.mention_user_ids == [ctx.user_id]
    manual = reply.(original, false, explicit)
    assert mentions(ctx) == [manual.message_id, both.message_id, ping.message_id]
  end

  test "вторая сессия получает изменение закладок и снятие упоминаний", ctx do
    id = send_id(ctx, "<@#{ctx.user_id}>")
    {client, _, _} = sync(ctx.port, ctx.user)
    {:ok, _} = save(ctx, id)

    {client, %{kind: {:event, %{kind: {:inbox_changed, %{bookmarks_changed: true}}}}}} =
      next_event(client)

    assert {:ok, %{message_ids: [^id]}} = rpc(ctx, "GetBookmarkIds", %M.GetBookmarkIdsRequest{})
    {:ok, _} = rpc(ctx, "DismissMentions", %M.DismissMentionsRequest{message_ids: [id]})

    {client, %{kind: {:event, %{kind: {:inbox_changed, %{dismissed_ids: [^id]}}}}}} =
      next_event(client)

    KitsulanWeb.GatewayClient.close(client)
    assert mentions(ctx) == []
    assert {:ok, %{entries: [_]}} = bookmarks(ctx)
  end

  test "блокировка скрывает прежние и исключает доставку новых упоминаний", ctx do
    first = send_id(ctx, "<@#{ctx.user_id}>")

    block = fn on ->
      call(
        ctx.conn,
        "kitsulan.relationship.v1.RelationshipService",
        "SetBlocked",
        %Kitsulan.Relationship.V1.SetBlockedRequest{user_id: ctx.owner_id, blocked: on},
        token: ctx.user
      )
    end

    {:ok, _} = block.(true)
    send_id(ctx, "<@#{ctx.user_id}> ещё")
    assert mentions(ctx) == []
    {:ok, _} = block.(false)
    assert mentions(ctx) == [first]
  end

  test "закладки личные, повтор безопасен, страницы идут по id, удаление оригинала убирает запись",
       ctx do
    a = send_id(ctx, "один")
    b = send_id(ctx, "два")
    assert {:ok, _} = save(ctx, b)
    assert {:ok, _} = save(ctx, a)
    assert {:ok, _} = save(ctx, a)
    assert {:ok, %{entries: []}} = bookmarks(%{ctx | user: ctx.owner})
    assert {:ok, %{entries: [%{message_id: ^b}, %{message_id: ^a}]}} = bookmarks(ctx)

    assert {:ok, %{entries: [%{message: %{content: "один"}}]}} =
             rpc(ctx, "GetBookmarks", %M.GetBookmarksRequest{before_id: b, limit: 1})

    assert {:ok, _} =
             rpc(%{ctx | user: ctx.owner}, "DeleteMessages", %M.DeleteMessagesRequest{
               channel_id: ctx.public,
               message_ids: [b]
             })

    assert {:ok, %{entries: [%{message_id: ^a}]}} = bookmarks(ctx)
    assert {:error, "not_found", _, _} = save(ctx, b)
  end

  test "лимит меняет только администратор, существующие записи сохраняются", ctx do
    change = fn token, n ->
      call(
        ctx.conn,
        "kitsulan.instance.v1.InstanceService",
        "UpdateInstanceSettings",
        %I.UpdateInstanceSettingsRequest{max_bookmarks: n},
        token: token
      )
    end

    assert {:error, "permission_denied", _, _} = change.(ctx.user, 1)
    assert {:error, "invalid_argument", _, _} = change.(ctx.owner, 0)
    a = send_id(ctx, "а")
    b = send_id(ctx, "б")
    assert {:ok, _} = save(ctx, a)
    assert {:ok, %{max_bookmarks: 1}} = change.(ctx.owner, 1)
    assert {:ok, _} = save(ctx, a)
    assert {:error, "failed_precondition", _, _} = save(ctx, b)
    assert {:ok, %{max_bookmarks: 2}} = change.(ctx.owner, 2)
    assert {:ok, _} = save(ctx, b)
    assert {:ok, _} = change.(ctx.owner, 1)
    assert {:ok, %{entries: [_, _]}} = bookmarks(ctx)
  end

  test "потеря доступа не раскрывает авторов и текст, закладку можно убрать", ctx do
    a = send_id(ctx, "<@#{ctx.user_id}>")
    assert {:ok, _} = save(ctx, a)
    assert mentions(ctx) == [a]

    req = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.public,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        deny: Kitsulan.Guilds.Permissions.mask([:read_history])
      }
    }

    {:ok, _} = call(ctx.conn, @guilds, "SetPermissionOverwrite", req, token: ctx.owner)

    assert {:ok, %{entries: [%{message_id: ^a, message: nil, members: []}], users: []}} =
             bookmarks(ctx)

    assert mentions(ctx) == []
    assert {:error, "permission_denied", _, _} = save(ctx, a)
    assert {:ok, _} = rpc(ctx, "SetBookmark", %M.SetBookmarkRequest{message_id: a})
    assert {:ok, %{entries: []}} = bookmarks(ctx)
  end

  test "отключённые массовые упоминания не добавляются, прямые сохраняются", ctx do
    req = %Kitsulan.Settings.V1.SetNotificationSettingsRequest{
      guild_id: ctx.guild_id,
      suppress_everyone: true
    }

    {:ok, _} =
      call(ctx.conn, "kitsulan.settings.v1.SettingsService", "SetNotificationSettings", req,
        token: ctx.user
      )

    send_id(ctx, "@everyone")
    id = send_id(ctx, "<@#{ctx.user_id}>")
    assert mentions(ctx) == [id]
  end

  test "страница пропускает закрытый канал и возвращает более старое упоминание", ctx do
    older = send_id(ctx, "<@#{ctx.user_id}>")

    {:ok, %{channel: c}} =
      call(
        ctx.conn,
        @guilds,
        "CreateChannel",
        %G.CreateChannelRequest{
          guild_id: ctx.guild_id,
          name: "временный",
          kind: :CHANNEL_KIND_TEXT
        },
        token: ctx.owner
      )

    newer = send_id(%{ctx | public: c.channel_id}, "<@#{ctx.user_id}>")
    assert mentions(ctx, limit: 1) == [newer]

    req = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: c.channel_id,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        deny: Kitsulan.Guilds.Permissions.mask([:view_channel])
      }
    }

    {:ok, _} = call(ctx.conn, @guilds, "SetPermissionOverwrite", req, token: ctx.owner)
    assert mentions(ctx, limit: 1) == [older]
  end

  test "роли, все, прямые, выбор сообщества, страницы, очистка и семь суток", ctx do
    {:ok, %{role: role}} =
      call(
        ctx.conn,
        @guilds,
        "CreateRole",
        %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "лисы"},
        token: ctx.owner
      )

    {:ok, _} =
      call(
        ctx.conn,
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

    a = send_id(ctx, "привет <@#{ctx.user_id}>")
    b = send_id(ctx, "@everyone")
    c = send_id(ctx, "<@&#{role.role_id}>")
    send_id(ctx, "без упоминания")
    assert mentions(ctx) == [c, b, a]
    assert mentions(ctx, guild_id: ctx.guild_id, exclude_roles: true) == [b, a]
    assert mentions(ctx, exclude_everyone: true) == [c, a]
    assert mentions(ctx, limit: 1, before_id: c) == [b]
    assert mentions(ctx, guild_id: ctx.guild_id + 1) == []
    assert mentions(%{ctx | user: ctx.owner}) == []
    {:ok, _} = rpc(ctx, "DismissMentions", %M.DismissMentionsRequest{message_ids: [b, c]})
    assert mentions(ctx) == [a]

    Repo.query!(
      "UPDATE recent_mentions SET delivered_at=now()-interval '8 days' WHERE user_id=$1",
      [ctx.user_id]
    )

    assert mentions(ctx) == []
    assert Inbox.sweep() == 1
  end

  test "личные сообщения доступны для закладок, но обычное ЛС не является упоминанием", ctx do
    {:ok, %{channel: %{channel_id: dm}}} =
      call(
        ctx.conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %Kitsulan.Direct.V1.OpenDirectChannelRequest{user_id: ctx.user_id},
        token: ctx.owner
      )

    ctx = %{ctx | public: dm}
    id = send_id(ctx, "привет")
    assert {:ok, _} = save(ctx, id)
    assert {:ok, %{entries: [%{message: %{guild_id: 0, content: "привет"}}]}} = bookmarks(ctx)
    assert mentions(ctx) == []
  end
end
