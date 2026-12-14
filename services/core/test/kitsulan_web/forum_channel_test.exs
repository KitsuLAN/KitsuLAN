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
