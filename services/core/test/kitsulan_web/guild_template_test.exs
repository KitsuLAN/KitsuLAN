defmodule KitsulanWeb.GuildTemplateTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.{Channel, Guild, Overwrite, Role}
  alias Kitsulan.Repo

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp create(ctx, t, initial \\ []) do
    req = %G.CreateGuildRequest{name: "Клуб", template: t, initial_channels: initial}
    call(ctx.conn, "kitsulan.guild.v1.GuildService", "CreateGuild", req, token: ctx.owner)
  end

  test "локальные ссылки, настройки, права и категория после дочернего канала", ctx do
    unknown = Integer.pow(2, 63)

    t = %G.GuildTemplate{
      everyone_permissions: 0,
      roles: [
        %G.TemplateRole{
          name: "Игрок",
          color: 0xABCDEF,
          hoist: true,
          mentionable: true,
          permissions: unknown + 2
        }
      ],
      channels: [
        %G.TemplateChannel{
          kind: :CHANNEL_KIND_NEWS,
          name: "news",
          parent: 3,
          nsfw: true,
          topic: "Планы",
          slowmode_ms: 10000,
          overwrites: [
            %G.TemplateOverwrite{role: 0, deny: 2},
            %G.TemplateOverwrite{role: 1, allow: unknown + 2}
          ]
        },
        %G.TemplateChannel{
          kind: :CHANNEL_KIND_VOICE,
          name: "AFK",
          user_limit: 12,
          bitrate: 32000
        },
        %G.TemplateChannel{kind: :CHANNEL_KIND_CATEGORY, name: "Игры"}
      ],
      system_channel: 1,
      afk_channel: 2,
      afk_timeout_s: 600,
      suppress_join_notices: true,
      verification_level: :VERIFICATION_LEVEL_MEDIUM,
      default_notification_level: :NOTIFICATION_LEVEL_MENTIONS,
      explicit_content_filter: 2
    }

    assert {:ok, %{guild: g}} = create(ctx, t)
    assert g.verification_level == t.verification_level
    assert g.default_notification_level == t.default_notification_level
    assert g.explicit_content_filter == 2 and g.afk_timeout_s == 600 and g.suppress_join_notices

    assert Repo.get!(Role, g.guild_id).permissions ==
             Kitsulan.Guilds.Permissions.mask([:change_profile, :use_entrance_sounds])

    role = Repo.get_by!(Role, guild_id: g.guild_id, position: 1)
    assert role.permissions == 2 and role.color == 0xABCDEF and role.hoist and role.mentionable
    news = Repo.get!(Channel, g.system_channel_id)

    assert news.kind == :news and news.topic == "Планы" and news.slowmode_ms == 10000 and
             news.nsfw

    assert Repo.get!(Channel, news.parent_id).kind == :category
    assert Repo.get_by!(Overwrite, channel_id: news.id, target_id: role.id).allow == 2
    assert Repo.get_by!(Overwrite, channel_id: news.id, target_id: g.guild_id).deny == 2

    assert %Channel{kind: :voice, bitrate: 32000, user_limit: 12} =
             Repo.get!(Channel, g.afk_channel_id)
  end

  test "форум и медиаканал из шаблона сохраняют настройки и получают новые id тегов", ctx do
    tag = %G.ForumTag{name: "Турнир", emoji: %G.ForumEmoji{emoji_name: "🏆"}}

    settings = %G.ForumSettings{
      require_tag: true,
      tag_change: {:available_tags, %G.ForumTags{tags: [tag]}}
    }

    template = %G.GuildTemplate{
      channels: [
        %G.TemplateChannel{
          kind: :CHANNEL_KIND_FORUM,
          name: "игры",
          forum: settings,
          default_auto_archive_minutes: 60,
          default_thread_slowmode_ms: 5000
        },
        %G.TemplateChannel{kind: :CHANNEL_KIND_MEDIA, name: "фото", forum: settings}
      ]
    }

    assert {:ok, %{guild: guild}} = create(ctx, template)
    forum = Repo.get_by!(Channel, guild_id: guild.guild_id, kind: :forum)
    media = Repo.get_by!(Channel, guild_id: guild.guild_id, kind: :media)
    assert media.forum.layout == 2 and media.forum.require_tag
    assert forum.default_auto_archive_minutes == 60 and forum.default_thread_slowmode_ms == 5000
    assert hd(forum.forum.tags).emoji_name == "🏆"
    assert hd(forum.forum.tags).id != hd(media.forum.tags).id
  end

  test "ошибки ссылок, лимитов и настроек не оставляют сообществ", ctx do
    n = Repo.aggregate(Guild, :count)
    c = %G.TemplateChannel{kind: :CHANNEL_KIND_TEXT, name: "test"}
    o = %G.TemplateOverwrite{role: 0}

    for t <- [
          %{channels: [%{c | parent: 1}]},
          %{channels: [c], afk_channel: 1},
          %{system_channel: 2},
          %{channels: [%{c | overwrites: [o, o]}]},
          %{channels: [%{c | overwrites: [%{o | role: 1}]}]},
          %{channels: List.duplicate(c, 501)},
          %{roles: List.duplicate(%G.TemplateRole{name: "r"}, 250)},
          %{afk_timeout_s: 1},
          %{explicit_content_filter: 3},
          %{roles: [%G.TemplateRole{name: " "}]}
        ] do
      assert {:error, "invalid_argument", _, _} = create(ctx, struct!(G.GuildTemplate, t))
    end

    assert {:error, "invalid_argument", _, _} =
             create(ctx, %G.GuildTemplate{}, [
               %G.InitialChannel{name: "a", kind: :CHANNEL_KIND_TEXT}
             ])

    assert Repo.aggregate(Guild, :count) == n
  end

  test "шаблон с 250 ролями и 500 каналами без системного канала", ctx do
    c = %G.TemplateChannel{kind: :CHANNEL_KIND_TEXT, name: "chat"}
    roles = for i <- 1..249, do: %G.TemplateRole{name: "Role #{i}"}

    assert {:ok, %{guild: guild}} =
             create(ctx, %G.GuildTemplate{roles: roles, channels: List.duplicate(c, 500)})

    assert Repo.get_by!(Role, guild_id: guild.guild_id, position: 249).name == "Role 249"
    assert guild.system_channel_id == 0
    assert Repo.get_by!(Channel, guild_id: guild.guild_id, position: 499).name == "chat"
  end
end
