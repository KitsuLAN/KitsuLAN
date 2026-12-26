defmodule KitsulanWeb.ForumChannelTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.Channel
  alias Kitsulan.Repo
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"
  @forum :CHANNEL_KIND_FORUM
  @media :CHANNEL_KIND_MEDIA
  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp create(ctx, kind, opts) do
    request =
      struct!(
        %G.CreateChannelRequest{guild_id: ctx.guild_id, name: "Наши Игры", kind: kind},
        opts
      )

    call(ctx.conn, @guilds, "CreateChannel", request, token: ctx.owner)
  end

  defp update(ctx, id, fields) do
    request = struct!(%G.UpdateChannelRequest{guild_id: ctx.guild_id, channel_id: id}, fields)
    call(ctx.conn, @guilds, "UpdateChannel", request, token: ctx.owner)
  end

  defp tags(channel) do
    {:available_tags, list} = channel.forum.tag_change
    list.tags
  end

  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Thread.V1, as: T
  @messages "kitsulan.message.v1.MessageService"
  @threads "kitsulan.thread.v1.ThreadService"

  test "индикатор новых публикаций форума и медиаканала сохраняется независимо от уровня", ctx do
    set = fn channel_id, hide ->
      request = %Kitsulan.Settings.V1.SetNotificationSettingsRequest{
        guild_id: ctx.guild_id,
        channel_id: channel_id,
        hide_new_posts: hide,
        unread_badges: :NOTIFICATION_LEVEL_ALL
      }

      call(ctx.conn, "kitsulan.settings.v1.SettingsService", "SetNotificationSettings", request,
        token: ctx.user
      )
    end

    assert {:error, "invalid_argument", _, _} = set.(ctx.public, true)

    for kind <- [@forum, @media] do
      {:ok, %{channel: channel}} = create(ctx, kind, [])
      id = channel.channel_id
      assert {:ok, %{settings: %{hide_new_posts: true}}} = set.(id, true)
      assert {:ok, %{settings: %{hide_new_posts: true}}} = set.(id, nil)
      {_, ready, _} = sync(ctx.port, ctx.user)

      assert %{hide_new_posts: true, unread_badges: :NOTIFICATION_LEVEL_ALL} =
               Enum.find(ready.notification_settings, &(&1.channel_id == id))

      assert {:ok, %{settings: %{hide_new_posts: false}}} = set.(id, false)
    end
  end

  defp publish_post(ctx, channel, opts) do
    request =
      struct!(
        %M.CreateForumPostRequest{
          channel_id: channel,
          name: " Поиск группы ",
          content: " Кто с нами? ",
          nonce: 42
        },
        opts
      )

    call(ctx.conn, @messages, "CreateForumPost", request, token: ctx.user)
  end

  defp patch_post(ctx, id, fields) do
    call(
      ctx.conn,
      @threads,
      "UpdateThread",
      struct!(%T.UpdateThreadRequest{thread_id: id}, fields),
      token: ctx.user
    )
  end

  defp search(ctx, channel, opts) do
    req = struct!(%T.SearchThreadsRequest{channel_id: channel}, opts)
    call(ctx.conn, @threads, "SearchThreads", req, token: ctx.user)
  end

  test "форум ошибок — только роль тестировщика и администраторы, включая историю после снятия роли",
       ctx do
    alias Kitsulan.Guilds.Permissions
    run = fn method, request -> call(ctx.conn, @guilds, method, request, token: ctx.owner) end

    {:ok, %{role: role}} =
      run.("CreateRole", %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "Тестировщики"})

    roles = fn uid, ids ->
      run.("UpdateMember", %G.UpdateMemberRequest{
        guild_id: ctx.guild_id,
        user_id: uid,
        replace_roles: true,
        role_ids: ids
      })
    end

    forum = %G.ForumSettings{feedback: true}

    closed = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id,
      deny: Permissions.mask([:view_channel])
    }

    tester = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: role.role_id,
      allow:
        Permissions.mask([
          :view_channel,
          :read_history,
          :send_messages,
          :send_messages_in_threads
        ])
    }

    assert {:error, "invalid_argument", _, _} = create(ctx, @forum, forum: forum)

    assert {:error, "invalid_argument", _, _} =
             create(ctx, @forum, forum: forum, overwrites: [closed])

    assert {:error, "invalid_argument", _, _} =
             create(ctx, @media, forum: forum, overwrites: [closed, tester])

    {:ok, %{channel: c}} = create(ctx, @forum, forum: forum, overwrites: [closed, tester])
    id = c.channel_id
    assert c.forum.feedback
    assert Repo.get!(Channel, id).forum.feedback

    assert {:ok, %{channel: %{forum: %{feedback: true}}}} =
             update(ctx, id, forum: %G.ForumSettings{match_all: true})

    for {method, req} <- [
          {"DeletePermissionOverwrite",
           %G.DeletePermissionOverwriteRequest{
             guild_id: ctx.guild_id,
             channel_id: id,
             target: closed.target,
             target_id: ctx.guild_id
           }},
          {"SetPermissionOverwrite",
           %G.SetPermissionOverwriteRequest{
             guild_id: ctx.guild_id,
             channel_id: id,
             overwrite: %{closed | deny: 0, allow: closed.deny}
           }},
          {"ReplacePermissionOverwrites",
           %G.ReplacePermissionOverwritesRequest{guild_id: ctx.guild_id, channel_id: id}}
        ] do
      assert {:error, "invalid_argument", _, _} = run.(method, req)
    end

    assert {:error, _, _, _} = publish_post(ctx, id, [])
    assert {:error, _, _, _} = search(ctx, id, [])
    {:ok, _} = roles.(ctx.user_id, [role.role_id])

    {:ok, %{thread: post}} =
      publish_post(ctx, id, name: "Ошибка входа", content: "Шаги и результат")

    assert {:ok, %{total: 1}} = search(ctx, id, archived: false)

    assert {:ok, %{messages: [_]}} =
             Kitsulan.Messages.history(ctx.guild_id, ctx.owner_id, post.thread_id, nil, 10)

    {:ok, %{invite: invite}} =
      run.("CreateInvite", %G.CreateInviteRequest{guild_id: ctx.guild_id})

    {:ok, second} =
      call(
        ctx.conn,
        "kitsulan.identity.v1.IdentityService",
        "Register",
        %Kitsulan.Identity.V1.RegisterRequest{
          username: "secondtester",
          password: "пароль-тестировщика",
          instance_invite: invite.code
        }
      )

    history = fn ->
      Kitsulan.Messages.history(ctx.guild_id, second.user.user_id, post.thread_id, nil, 10)
    end

    assert {:error, _} = history.()
    {:ok, _} = roles.(second.user.user_id, [role.role_id])
    assert {:ok, %{messages: [_]}} = history.()
    say(ctx.conn, second.session.token, post.thread_id, "Воспроизводится")
    assert {:ok, %{messages: [_, _]}} = history.()

    {:ok, _} = roles.(ctx.user_id, [])
    assert {:error, _, _, _} = search(ctx, id, archived: false)

    assert {:error, _} =
             Kitsulan.Messages.history(ctx.guild_id, ctx.user_id, post.thread_id, nil, 10)
  end

  test "поиск по заголовку, любой или все теги, порядок и страницы архива", ctx do
    tags = %G.ForumTags{tags: [%G.ForumTag{name: "Рейд"}, %G.ForumTag{name: "Вечер"}]}

    {:ok, %{channel: c}} =
      create(ctx, @forum, forum: %G.ForumSettings{tag_change: {:available_tags, tags}})

    [x, y] = tags(c)

    {:ok, %{thread: a}} =
      publish_post(ctx, c.channel_id, name: "Группа 100%", applied_tags: [x.id])

    {:ok, %{thread: b}} =
      publish_post(ctx, c.channel_id, name: "Ищем группу", applied_tags: [x.id, y.id])

    {:ok, %{thread: other}} = publish_post(ctx, c.channel_id, name: "Группа 1000")
    say(ctx.conn, ctx.owner, a.thread_id, "новый ответ")
    for t <- [a, b], do: assert({:ok, _} = patch_post(ctx, t.thread_id, archived: true))
    filter = [archived: true, name: "ГРУП", tags: [x.id, y.id], limit: 1]

    {:ok, page} =
      search(ctx, c.channel_id, [sort: :THREAD_SEARCH_SORT_LAST_MESSAGE_TIME] ++ filter)

    assert page.total == 2 and page.has_more and hd(page.threads).thread_id == a.thread_id
    {:ok, page} = search(ctx, c.channel_id, [sort: :THREAD_SEARCH_SORT_CREATION_TIME] ++ filter)
    assert hd(page.threads).thread_id == b.thread_id

    {:ok, page} =
      search(ctx, c.channel_id, [offset: 1, sort: :THREAD_SEARCH_SORT_CREATION_TIME] ++ filter)

    refute page.has_more
    assert hd(page.threads).thread_id == a.thread_id
    {:ok, page} = search(ctx, c.channel_id, [match_all: true] ++ filter)
    assert page.total == 1 and hd(page.threads).thread_id == b.thread_id
    {:ok, page} = search(ctx, c.channel_id, name: "100%")
    assert page.total == 1 and hd(page.threads).thread_id == a.thread_id
    {:ok, page} = search(ctx, c.channel_id, archived: false)
    assert page.total == 1 and hd(page.threads).thread_id == other.thread_id

    assert {:error, "invalid_argument", _, _} =
             search(ctx, c.channel_id, tags: Enum.to_list(1..21))
  end

  defp unreads(ctx, channel, marks) do
    threads = for {id, ack} <- marks, do: %T.ForumCursor{thread_id: id, ack_message_id: ack}

    call(
      ctx.conn,
      @threads,
      "GetForumUnreads",
      %T.GetForumUnreadsRequest{channel_id: channel, threads: threads},
      token: ctx.owner
    )
  end

  test "отметки форума и поста независимы, ответы без вступления видны и в архиве", ctx do
    {:ok, %{channel: c}} = create(ctx, @forum, [])
    {:ok, %{channel: other}} = create(ctx, @forum, [])
    {:ok, %{thread: a}} = publish_post(ctx, c.channel_id, [])
    {:ok, %{thread: b}} = publish_post(ctx, other.channel_id, [])
    id = a.thread_id
    {client, synced, _} = sync(ctx.port, ctx.owner)

    assert Enum.find(synced.channel_states, &(&1.channel_id == c.channel_id)).last_message_id ==
             id

    assert Enum.find(synced.read_states, &(&1.channel_id == c.channel_id)).unread_count == 1
    Client.close(client)

    for channel <- [c.channel_id, id] do
      assert {:ok, _} =
               call(
                 ctx.conn,
                 @messages,
                 "AckRead",
                 %M.AckReadRequest{channel_id: channel, message_id: id},
                 token: ctx.owner
               )
    end

    reply = say(ctx.conn, ctx.user, id, "ответ")

    assert {:ok, %{threads: [%{thread_id: ^id, count: 1}]}} =
             unreads(ctx, c.channel_id, [{id, 0}, {b.thread_id, 0}])

    assert {:ok, %{threads: [%{count: 0}]}} =
             unreads(ctx, c.channel_id, [{id, reply.message.message_id}])

    {:ok, _} = patch_post(ctx, id, archived: true)
    assert {:ok, %{threads: [%{count: 1}]}} = unreads(ctx, c.channel_id, [{id, id}])

    # Архивная ветка отсутствует в Synced. История возвращает сохранённую
    # отметку читателя, а не последний ответ и не отметку автора.
    req = %M.GetHistoryRequest{channel_id: id, include_read_cursor: true}

    assert {:ok, %{last_read_message_id: ^id}} =
             call(ctx.conn, @messages, "GetHistory", req, token: ctx.owner)

    assert {:ok, %{last_read_message_id: 0}} =
             call(ctx.conn, @messages, "GetHistory", %{req | include_read_cursor: false},
               token: ctx.owner
             )

    assert {:error, "invalid_argument", _, _} =
             unreads(ctx, c.channel_id, List.duplicate({id, id}, 41))

    {client, synced, _} = sync(ctx.port, ctx.owner)
    mark = Enum.find(synced.read_states, &(&1.channel_id == c.channel_id))
    assert mark.last_read_message_id == id and mark.unread_count == 0
    Client.close(client)
  end

  test "поиск и счётчики требуют права читать историю медиаканала", ctx do
    overwrite = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id,
      deny: Kitsulan.Guilds.Permissions.mask([:read_history])
    }

    {:ok, %{channel: c}} = create(ctx, @media, overwrites: [overwrite])
    assert {:error, "permission_denied", _, _} = search(ctx, c.channel_id, [])

    assert {:error, "permission_denied", _, _} =
             unreads(%{ctx | owner: ctx.user}, c.channel_id, [])
  end

  test "публикация создаёт первое сообщение, участника, теги и отдельный поток ответов", ctx do
    tags = %G.ForumTags{
      tags: [%G.ForumTag{name: "Рейд"}, %G.ForumTag{name: "Решено", moderated: true}]
    }

    {:ok, %{channel: c}} =
      create(ctx, @forum,
        forum: %G.ForumSettings{require_tag: true, tag_change: {:available_tags, tags}}
      )

    [open, mod] = tags(c)
    assert {:error, "invalid_argument", _, _} = publish_post(ctx, c.channel_id, [])

    assert {:error, "permission_denied", _, _} =
             publish_post(ctx, c.channel_id, applied_tags: [mod.id])

    assert {:error, "invalid_argument", _, _} =
             publish_post(ctx, c.channel_id, applied_tags: [999])

    {:ok, %{thread: t, message: msg, pts: 1}} =
      publish_post(ctx, c.channel_id, applied_tags: [open.id])

    assert t.name == "Поиск группы" and t.owner_id == ctx.user_id
    assert t.applied_tags == [open.id]
    assert t.self_member.interacted and t.member_count == 1
    assert t.kind == :THREAD_KIND_PUBLIC and not t.from_message
    assert t.message_count == 0 and t.last_message_id == t.thread_id
    assert msg.content == "Кто с нами?" and msg.nonce == 42
    assert msg.channel_id == t.thread_id and msg.message_id == t.thread_id
    reply = say(ctx.conn, ctx.owner, t.thread_id, "Я!")

    {:ok, history} =
      call(ctx.conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: t.thread_id},
        token: ctx.user
      )

    assert Enum.map(history.messages, & &1.message_id) == [
             msg.message_id,
             reply.message.message_id
           ]

    assert Repo.get!(Kitsulan.Threads.Thread, t.thread_id).message_count == 1

    assert {:error, "permission_denied", _, _} =
             patch_post(ctx, t.thread_id, applied_tags: %T.PostTags{ids: [mod.id]})

    {:ok, %{thread: updated}} =
      patch_post(%{ctx | user: ctx.owner}, t.thread_id, applied_tags: %T.PostTags{ids: [mod.id]})

    assert updated.applied_tags == [mod.id]

    assert {:error, "permission_denied", _, _} =
             patch_post(ctx, t.thread_id, applied_tags: %T.PostTags{ids: [open.id]})
  end

  test "ошибка первого сообщения откатывает ветку, поток и участие, не тратит медленный режим",
       ctx do
    {:ok, %{channel: c}} = create(ctx, @forum, slowmode_ms: 60_000)

    counts = fn ->
      for schema <- [Kitsulan.Threads.Thread, Kitsulan.Threads.Member, Kitsulan.Messages.Stream],
          do: Repo.aggregate(schema, :count)
    end

    initial = counts.()
    assert {:error, "invalid_argument", _, _} = publish_post(ctx, c.channel_id, content: "  ")
    assert counts.() == initial
    assert {:ok, _} = publish_post(ctx, c.channel_id, [])

    assert {:error, "resource_exhausted", %{reason: :ERROR_REASON_SLOWMODE}, _} =
             publish_post(ctx, c.channel_id, [])

    assert {:error, "invalid_argument", _, _} = publish_post(ctx, ctx.public, [])
    {:ok, %{channel: media}} = create(ctx, @media, [])
    assert {:error, "invalid_argument", _, _} = publish_post(ctx, media.channel_id, [])

    for id <- [c.channel_id, media.channel_id] do
      assert {:error, "invalid_argument", _, _} =
               call(
                 ctx.conn,
                 @threads,
                 "CreateThread",
                 %T.CreateThreadRequest{channel_id: id, name: "обход"},
                 token: ctx.owner
               )
    end
  end

  test "право публикации отдельно от создания обычных веток и ответов", ctx do
    perms = Kitsulan.Guilds.Permissions

    overwrite = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id,
      deny: perms.mask([:create_public_threads, :send_messages_in_threads])
    }

    {:ok, %{channel: c}} = create(ctx, @forum, overwrites: [overwrite])
    {:ok, %{thread: t}} = publish_post(ctx, c.channel_id, [])

    assert {:error, "permission_denied", _, _} =
             call(
               ctx.conn,
               @messages,
               "SendMessage",
               %M.SendMessageRequest{channel_id: t.thread_id, content: "Ответ"},
               token: ctx.user
             )

    {:ok, %{channel: other}} =
      create(ctx, @forum, overwrites: [%{overwrite | deny: perms.mask([:send_messages])}])

    assert {:error, "permission_denied", _, _} = publish_post(ctx, other.channel_id, [])
  end

  test "новая публикация видна без подписки на ветки, автор её уже прочёл", ctx do
    {:ok, %{channel: c}} = create(ctx, @forum, [])
    {client, _, _} = sync(ctx.port, ctx.owner)
    {:ok, %{thread: t}} = publish_post(ctx, c.channel_id, [])
    {client, %{kind: {:event, %{kind: {:thread_created, event}}}}} = next_event(client)
    assert event.newly_created and event.thread.thread_id == t.thread_id
    Client.close(client)
    {author, synced, _} = sync(ctx.port, ctx.user)
    mark = Enum.find(synced.read_states, &(&1.channel_id == c.channel_id))
    assert mark.last_read_message_id == t.thread_id and mark.unread_count == 0
    Client.close(author)
  end

  test "шлюз передаёт пост раньше сообщения, карточка читает начало и после архивации", ctx do
    {:ok, %{channel: c}} = create(ctx, @forum, [])
    {client, _, _} = sync(ctx.port, ctx.owner)

    client =
      send_kind(client, :subscribe_threads, %Kitsulan.Gateway.V1.SubscribeThreads{
        guild_id: ctx.guild_id,
        active: true
      })

    {client, _} = next_ephemeral(client, :thread_list_sync)
    {:ok, %{thread: t}} = publish_post(ctx, c.channel_id, [])
    {client, %{kind: {:event, %{kind: {:thread_created, created}}}}} = next_event(client)
    assert created.thread.thread_id == t.thread_id
    {client, %{kind: {:event, %{kind: {:message_created, sent}}}}} = next_event(client)
    assert sent.message.message_id == t.thread_id
    Client.close(client)
    say(ctx.conn, ctx.owner, t.thread_id, "Ответ")

    req = %M.GetHistoriesRequest{
      requests: [
        %M.GetHistoryRequest{channel_id: t.thread_id, anchor: {:around_id, t.thread_id}, limit: 1}
      ]
    }

    for archived <- [false, true] do
      if archived, do: assert({:ok, _} = patch_post(ctx, t.thread_id, archived: true))

      {:ok, %{channels: [%{result: {:page, page}}]}} =
        call(ctx.conn, @messages, "GetHistories", req, token: ctx.owner)

      assert [first] = page.messages
      assert first.message_id == t.thread_id
    end
  end

  test "один закреплённый пост, архив снимает закрепление", ctx do
    {:ok, %{channel: c}} = create(ctx, @forum, [])
    {:ok, %{thread: a}} = publish_post(ctx, c.channel_id, [])
    {:ok, %{thread: b}} = publish_post(ctx, c.channel_id, [])
    assert {:error, "permission_denied", _, _} = patch_post(ctx, a.thread_id, pinned: true)
    mod = %{ctx | user: ctx.owner}
    assert {:ok, %{thread: %{pinned: true}}} = patch_post(mod, a.thread_id, pinned: true)
    assert {:ok, %{thread: %{pinned: true}}} = patch_post(mod, b.thread_id, pinned: true)
    refute Repo.get!(Kitsulan.Threads.Thread, a.thread_id).pinned
    assert {:ok, %{thread: %{pinned: false}}} = patch_post(mod, b.thread_id, archived: true)
  end

  test "форум в категории, данные в базе и новом снимке шлюза", ctx do
    {:ok, %{channel: parent}} = create(ctx, :CHANNEL_KIND_CATEGORY, [])
    reaction = %G.ForumEmoji{emoji_name: "🎮"}
    tag = %G.ForumTag{name: "Рейд", emoji: reaction, moderated: true}

    settings = %G.ForumSettings{
      layout: :FORUM_LAYOUT_LIST,
      sort: :FORUM_SORT_CREATION_TIME,
      match_all: true,
      require_tag: true,
      default_reaction: reaction,
      tag_change: {:available_tags, %G.ForumTags{tags: [tag]}}
    }

    topic = String.duplicate("я", 4096)

    {:ok, %{channel: c}} =
      create(ctx, @forum,
        parent_id: parent.channel_id,
        topic: topic,
        slowmode_ms: 5000,
        default_auto_archive_minutes: 60,
        default_thread_slowmode_ms: 1000,
        forum: settings
      )

    assert c.kind == @forum and c.parent_id == parent.channel_id
    assert c.name == "наши-игры" and c.topic == topic
    [saved] = tags(c)
    assert saved.id > 0 and saved.moderated and saved.emoji == reaction
    assert c.forum.match_all and c.forum.require_tag
    assert c.forum.layout == :FORUM_LAYOUT_LIST and c.forum.sort == :FORUM_SORT_CREATION_TIME
    assert c.default_auto_archive_minutes == 60 and c.default_thread_slowmode_ms == 1000
    assert c.slowmode_ms == 5000
    assert KitsulanWeb.Rpc.Proto.channel(Repo.get!(Channel, c.channel_id)) == c
    {client, synced, _} = sync(ctx.port, ctx.user)
    assert c in hd(synced.guilds).structure.channels
    Client.close(client)

    {:ok, %{channel: updated}} =
      update(ctx, c.channel_id,
        forum: %G.ForumSettings{
          require_tag: false,
          default_reaction: %G.ForumEmoji{},
          sort: :FORUM_SORT_UNSPECIFIED
        }
      )

    refute updated.forum.require_tag
    assert updated.forum.match_all and updated.forum.sort == :FORUM_SORT_UNSPECIFIED
    assert is_nil(updated.forum.default_reaction)
    assert tags(updated) == [saved]
    assert KitsulanWeb.Rpc.Proto.channel(Repo.get!(Channel, c.channel_id)) == updated
  end

  test "медиаканал, точечные правки тегов и очистка списка", ctx do
    {:ok, %{channel: c}} = create(ctx, @media, [])
    assert c.forum.layout == :FORUM_LAYOUT_GRID

    for name <- ["Фото", "Видео"] do
      {:ok, _} =
        update(ctx, c.channel_id,
          forum: %G.ForumSettings{tag_change: {:add_tag, %G.ForumTag{name: name}}}
        )
    end

    {:ok, %{channel: first}} =
      update(ctx, c.channel_id, forum: %G.ForumSettings{hide_downloads: true})

    [photo, video] = tags(first)
    assert photo.name == "Фото" and video.name == "Видео"

    {:ok, %{channel: second}} =
      update(ctx, c.channel_id,
        forum: %G.ForumSettings{tag_change: {:update_tag, %{video | name: "Клипы"}}}
      )

    assert tags(second) == [photo, %{video | name: "Клипы"}]

    {:ok, %{channel: third}} =
      update(ctx, c.channel_id, forum: %G.ForumSettings{tag_change: {:delete_tag, video.id}})

    assert tags(third) == [photo] and third.forum.hide_downloads

    assert {:error, "invalid_argument", _, _} =
             update(ctx, c.channel_id,
               forum: %G.ForumSettings{tag_change: {:delete_tag, video.id}}
             )

    {:ok, %{channel: last}} =
      update(ctx, c.channel_id,
        forum: %G.ForumSettings{tag_change: {:available_tags, %G.ForumTags{}}}
      )

    assert tags(last) == []
    assert Repo.get!(Channel, c.channel_id).forum.tags == []
  end

  test "две одновременные правки не теряют теги", ctx do
    {:ok, %{channel: c}} = create(ctx, @forum, [])

    tasks =
      for name <- ["Первый", "Второй"] do
        Task.async(fn ->
          update(ctx, c.channel_id,
            forum: %G.ForumSettings{tag_change: {:add_tag, %G.ForumTag{name: name}}}
          )
        end)
      end

    for task <- tasks, do: assert({:ok, _} = Task.await(task))
    tags = Repo.get!(Channel, c.channel_id).forum.tags
    assert Enum.sort(Enum.map(tags, & &1.name)) == Enum.sort(["Первый", "Второй"])
  end

  test "закрытый форум скрыт от участника, приглашение и удаление канала", ctx do
    deny = %G.PermissionOverwrite{
      target: :OVERWRITE_TARGET_ROLE,
      target_id: ctx.guild_id,
      deny: Kitsulan.Guilds.Permissions.mask([:view_channel])
    }

    {:ok, %{channel: c}} = create(ctx, @forum, overwrites: [deny])
    {client, synced, _} = sync(ctx.port, ctx.user)
    refute Enum.any?(hd(synced.guilds).structure.channels, &(&1.channel_id == c.channel_id))
    Client.close(client)
    req = %G.CreateInviteRequest{guild_id: ctx.guild_id, channel_id: c.channel_id}

    assert {:ok, %{invite: invite}} =
             call(ctx.conn, @guilds, "CreateInvite", req, token: ctx.owner)

    assert invite.channel_id == c.channel_id
    del = %G.DeleteChannelRequest{guild_id: ctx.guild_id, channel_id: c.channel_id}
    assert {:ok, _} = call(ctx.conn, @guilds, "DeleteChannel", del, token: ctx.owner)
    assert Repo.get!(Channel, c.channel_id).deleted_at
    assert {:error, "not_found", _, _} = update(ctx, c.channel_id, name: "нет")
  end

  test "проверка прав, вида канала и настроек", ctx do
    assert {:error, "permission_denied", _, _} = create(%{ctx | owner: ctx.user}, @forum, [])

    assert {:error, "invalid_argument", _, _} =
             create(ctx, @forum, topic: String.duplicate("я", 4097))

    assert {:error, "invalid_argument", _, _} =
             create(ctx, :CHANNEL_KIND_TEXT, forum: %G.ForumSettings{})

    assert {:error, "invalid_argument", _, _} =
             update(ctx, ctx.public, forum: %G.ForumSettings{require_tag: true})

    for invalid <- [
          %G.ForumSettings{hide_downloads: true},
          %G.ForumSettings{sort: 42},
          %G.ForumSettings{default_reaction: %G.ForumEmoji{emoji_id: 123}}
        ] do
      assert {:error, "invalid_argument", _, _} = create(ctx, @forum, forum: invalid)
    end

    for kind <- [@forum, @media] do
      {:ok, %{channel: c}} = create(ctx, kind, [])

      assert {:error, "permission_denied", _, _} =
               update(%{ctx | owner: ctx.user}, c.channel_id,
                 forum: %G.ForumSettings{require_tag: true}
               )

      assert {:error, "invalid_argument", _, _} =
               update(ctx, c.channel_id, kind: :CHANNEL_KIND_TEXT)

      assert {:error, "invalid_argument", _, _} =
               call(
                 ctx.conn,
                 "kitsulan.message.v1.MessageService",
                 "SendMessage",
                 %Kitsulan.Message.V1.SendMessageRequest{
                   channel_id: c.channel_id,
                   content: "тест"
                 },
                 token: ctx.owner
               )
    end
  end
end
