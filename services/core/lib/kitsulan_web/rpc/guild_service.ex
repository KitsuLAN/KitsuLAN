defmodule KitsulanWeb.Rpc.GuildService do
  @moduledoc "Вызовы `kitsulan.guild.v1.GuildService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.guild.v1.GuildService"

  alias Kitsulan.{Error, Guilds, News}
  alias Kitsulan.Guild.V1, as: V1
  alias Kitsulan.Guilds.Visit
  alias KitsulanWeb.Rpc.{Limits, Proto}

  rpc "CreateGuild", V1.CreateGuildRequest, V1.CreateGuildResponse, idempotency_key: true
  rpc "UpdateGuild", V1.UpdateGuildRequest, V1.UpdateGuildResponse
  rpc "DeleteGuild", V1.DeleteGuildRequest, V1.DeleteGuildResponse
  rpc "UpdateGuildLobby", V1.UpdateGuildLobbyRequest, V1.UpdateGuildLobbyResponse
  rpc "TransferOwnership", V1.TransferOwnershipRequest, V1.TransferOwnershipResponse

  rpc "SetSecondFactorRequired",
      V1.SetSecondFactorRequiredRequest,
      V1.SetSecondFactorRequiredResponse

  rpc "SetGuildHeirs", V1.SetGuildHeirsRequest, V1.SetGuildHeirsResponse
  rpc "DeclineGuildHeir", V1.DeclineGuildHeirRequest, V1.DeclineGuildHeirResponse

  rpc "CreateChannel", V1.CreateChannelRequest, V1.CreateChannelResponse, idempotency_key: true
  rpc "UpdateChannel", V1.UpdateChannelRequest, V1.UpdateChannelResponse
  rpc "DeleteChannel", V1.DeleteChannelRequest, V1.DeleteChannelResponse

  rpc "SetPermissionOverwrite",
      V1.SetPermissionOverwriteRequest,
      V1.SetPermissionOverwriteResponse

  rpc "DeletePermissionOverwrite",
      V1.DeletePermissionOverwriteRequest,
      V1.DeletePermissionOverwriteResponse

  rpc "ReplacePermissionOverwrites",
      V1.ReplacePermissionOverwritesRequest,
      V1.ReplacePermissionOverwritesResponse

  rpc "ReorderChannels", V1.ReorderChannelsRequest, V1.ReorderChannelsResponse

  rpc "CreateRole", V1.CreateRoleRequest, V1.CreateRoleResponse, idempotency_key: true
  rpc "UpdateRole", V1.UpdateRoleRequest, V1.UpdateRoleResponse
  rpc "DeleteRole", V1.DeleteRoleRequest, V1.DeleteRoleResponse
  rpc "SetRoleHoistPositions", V1.SetRoleHoistPositionsRequest, V1.SetRoleHoistPositionsResponse

  rpc "ResetRoleHoistPositions",
      V1.ResetRoleHoistPositionsRequest,
      V1.ResetRoleHoistPositionsResponse

  rpc "ReorderRoles", V1.ReorderRolesRequest, V1.ReorderRolesResponse

  rpc "GetExpressionMetadata", V1.GetExpressionMetadataRequest, V1.GetExpressionMetadataResponse
  rpc "GetExpressionSource", V1.GetExpressionSourceRequest, V1.GetExpressionSourceResponse

  rpc "CloneGuildEmoji", V1.CloneGuildEmojiRequest, V1.CloneGuildEmojiResponse,
    idempotency_key: true

  rpc "CloneGuildSticker", V1.CloneGuildStickerRequest, V1.CloneGuildStickerResponse,
    idempotency_key: true

  rpc "ListGuildEmojis", V1.ListGuildEmojisRequest, V1.ListGuildEmojisResponse
  rpc "CreateGuildEmojis", V1.CreateGuildEmojisRequest, V1.CreateGuildEmojisResponse
  rpc "UpdateGuildEmoji", V1.UpdateGuildEmojiRequest, V1.UpdateGuildEmojiResponse
  rpc "DeleteGuildEmoji", V1.DeleteGuildEmojiRequest, V1.DeleteGuildEmojiResponse

  rpc "ListGuildStickers", V1.ListGuildStickersRequest, V1.ListGuildStickersResponse
  rpc "CreateGuildSticker", V1.CreateGuildStickerRequest, V1.CreateGuildStickerResponse
  rpc "UpdateGuildSticker", V1.UpdateGuildStickerRequest, V1.UpdateGuildStickerResponse
  rpc "DeleteGuildSticker", V1.DeleteGuildStickerRequest, V1.DeleteGuildStickerResponse

  rpc "UpdateMember", V1.UpdateMemberRequest, V1.UpdateMemberResponse
  rpc "MoveVoiceMember", V1.MoveVoiceMemberRequest, V1.MoveVoiceMemberResponse
  rpc "KickMember", V1.KickMemberRequest, V1.KickMemberResponse
  rpc "BanMember", V1.BanMemberRequest, V1.BanMemberResponse
  rpc "UnbanMember", V1.UnbanMemberRequest, V1.UnbanMemberResponse
  rpc "ListBans", V1.ListBansRequest, V1.ListBansResponse
  rpc "SearchMembers", V1.SearchMembersRequest, V1.SearchMembersResponse

  rpc "CreateInvite", V1.CreateInviteRequest, V1.CreateInviteResponse, idempotency_key: true
  rpc "ListInvites", V1.ListInvitesRequest, V1.ListInvitesResponse
  rpc "RevokeInvite", V1.RevokeInviteRequest, V1.RevokeInviteResponse
  rpc "GetInvite", V1.GetInviteRequest, V1.GetInviteResponse, auth: :none
  rpc "SetInviteVisit", V1.SetInviteVisitRequest, V1.SetInviteVisitResponse
  rpc "StartVisit", V1.StartVisitRequest, V1.StartVisitResponse
  rpc "EndVisit", V1.EndVisitRequest, V1.EndVisitResponse
  rpc "JoinVisit", V1.JoinVisitRequest, V1.JoinVisitResponse

  rpc "JoinByInvite", V1.JoinByInviteRequest, V1.JoinByInviteResponse
  # Свой адрес сообщества (паритет 2.3, Р364).
  rpc "GetVanityCode", V1.GetVanityCodeRequest, V1.GetVanityCodeResponse
  rpc "SetVanityCode", V1.SetVanityCodeRequest, V1.SetVanityCodeResponse
  rpc "LeaveGuild", V1.LeaveGuildRequest, V1.LeaveGuildResponse

  # Подписки на новостные каналы (Р359).
  rpc "ListIncomingWebhooks", V1.ListIncomingWebhooksRequest, V1.ListIncomingWebhooksResponse
  rpc "CreateIncomingWebhook", V1.CreateIncomingWebhookRequest, V1.CreateIncomingWebhookResponse
  rpc "RenameIncomingWebhook", V1.RenameIncomingWebhookRequest, V1.RenameIncomingWebhookResponse
  rpc "RotateIncomingWebhook", V1.RotateIncomingWebhookRequest, V1.RotateIncomingWebhookResponse
  rpc "DeleteIncomingWebhook", V1.DeleteIncomingWebhookRequest, V1.DeleteIncomingWebhookResponse
  rpc "FollowChannel", V1.FollowChannelRequest, V1.FollowChannelResponse
  rpc "ListChannelFollows", V1.ListChannelFollowsRequest, V1.ListChannelFollowsResponse
  rpc "DeleteChannelFollow", V1.DeleteChannelFollowRequest, V1.DeleteChannelFollowResponse

  rpc "GetChannelFollowerStats",
      V1.GetChannelFollowerStatsRequest,
      V1.GetChannelFollowerStatsResponse

  rpc "ExplainPermissions", V1.ExplainPermissionsRequest, V1.ExplainPermissionsResponse
  rpc "ListAuditLog", V1.ListAuditLogRequest, V1.ListAuditLogResponse

  # --- Гильдия ---

  def create_guild(%V1.CreateGuildRequest{} = r, ctx) do
    initial =
      Enum.map(
        r.initial_channels,
        &%{kind: Proto.channel_kind(&1.kind), name: &1.name, parent: &1.parent, url: &1.url}
      )

    with {:ok, guild} <-
           Guilds.create_guild(ctx.user.id, %{
             name: r.name,
             icon_blake3: r.icon_blake3,
             template: template(r.template),
             initial_channels: initial
           }) do
      {:ok, %V1.CreateGuildResponse{guild: Proto.guild(guild)}}
    end
  end

  defp template(nil), do: nil

  defp template(t) do
    %{
      everyone_permissions: t.everyone_permissions,
      roles:
        Enum.map(t.roles, &Map.take(&1, [:name, :permissions, :color, :hoist, :mentionable])),
      channels:
        Enum.map(t.channels, fn c ->
          c
          |> Map.take([
            :name,
            :parent,
            :url,
            :topic,
            :nsfw,
            :slowmode_ms,
            :bitrate,
            :user_limit,
            :overwrites,
            :default_auto_archive_minutes,
            :default_thread_slowmode_ms
          ])
          |> Map.put(:kind, Proto.channel_kind(c.kind))
          |> Map.put(:forum, forum_attrs(c.forum))
        end),
      verification_level:
        if(t.verification_level, do: Proto.verification_level(t.verification_level), else: :none),
      default_notification_level:
        if(t.default_notification_level,
          do: Proto.notification_level(t.default_notification_level),
          else: :inherit
        ),
      explicit_content_filter: t.explicit_content_filter,
      system_channel: t.system_channel,
      afk_channel: t.afk_channel,
      afk_timeout_s: t.afk_timeout_s || 300,
      suppress_join_notices: t.suppress_join_notices
    }
  end

  # Лобби (Ш5.4в2, Р169); свой домен — из настроек адреса инстанса (`PHX_HOST`): с него
  # встраивать нельзя (Р118).
  def update_guild_lobby(%V1.UpdateGuildLobbyRequest{} = r, ctx) do
    page = r.page || %Kitsulan.Page.V1.Page{}

    case Guilds.update_lobby(
           r.guild_id,
           ctx.user.id,
           r.expected_version,
           page,
           KitsulanWeb.Endpoint.host()
         ) do
      {:ok, {:updated, version, page}} ->
        {:ok, %V1.UpdateGuildLobbyResponse{version: version, page: page}}

      # Текущее лобби — в `details`: клиент показывает «лобби изменили».
      {:ok, {:conflict, version, page}} ->
        {:error,
         Error.new(:conflict, "лобби уже изменили: версия #{version}",
           reason: :version_changed,
           params: %{version: version},
           details: [%V1.GuildLobbyState{version: version, page: page}]
         )}

      {:error, _} = error ->
        error
    end
  end

  def update_guild(%V1.UpdateGuildRequest{} = r, ctx) do
    attrs = %{
      name: r.name,
      description: r.description,
      icon_blake3: r.icon_blake3,
      default_notification_level:
        r.default_notification_level &&
          (Proto.notification_level(r.default_notification_level) || :unknown),
      explicit_content_filter: r.explicit_content_filter,
      message_history_cutoff_ms: r.message_history_cutoff_ms,
      visits_enabled: r.visits_enabled,
      invites_paused: r.invites_paused,
      join_from_home: r.join_from_home,
      # Картинки сообщества (Р289).
      banner_blake3: r.banner_blake3,
      splash_blake3: r.splash_blake3,
      embed_splash_blake3: r.embed_splash_blake3,
      detached_banner: r.detached_banner,
      splash_card_alignment: splash_card_alignment(r.splash_card_alignment),
      # Системный и AFK-канал, корона владельца (паритет 2.3, Р364).
      system_channel_id: r.system_channel_id,
      suppress_join_notices: r.suppress_join_notices,
      afk_channel_id: r.afk_channel_id,
      afk_timeout_s: r.afk_timeout_s,
      hide_owner_crown: r.hide_owner_crown,
      flexible_channel_names: r.flexible_channel_names,
      verification_level:
        r.verification_level && (Proto.verification_level(r.verification_level) || :unknown),
      nsfw: r.nsfw,
      content_warning: r.content_warning,
      content_warning_text: r.content_warning_text,
      allow_emoji_cloning: r.allow_emoji_cloning,
      allow_sticker_cloning: r.allow_sticker_cloning,
      member_dms_disabled: r.member_dms_disabled
    }

    with {:ok, guild} <- Guilds.update_guild(r.guild_id, ctx.user.id, attrs) do
      {:ok, %V1.UpdateGuildResponse{guild: Proto.guild(guild)}}
    end
  end

  def delete_guild(%V1.DeleteGuildRequest{} = r, ctx) do
    with {:ok, _} <- Guilds.delete_guild(r.guild_id, ctx.user.id),
         do: {:ok, %V1.DeleteGuildResponse{}}
  end

  # Требование второго фактора от модераторов (паритет 2.3, Р364).
  def set_second_factor_required(%V1.SetSecondFactorRequiredRequest{} = r, ctx) do
    proof = Proto.proof(r.confirmation)

    with {:ok, guild} <-
           Guilds.set_second_factor_required(r.guild_id, ctx.user.id, r.required, proof) do
      {:ok, %V1.SetSecondFactorRequiredResponse{guild: Proto.guild(guild)}}
    end
  end

  # Наследники сообщества (Р288).
  def set_guild_heirs(%V1.SetGuildHeirsRequest{} = r, ctx) do
    with {:ok, guild} <-
           Guilds.set_heirs(r.guild_id, ctx.user.id, r.heir_ids, r.inherit_after_days) do
      {:ok, %V1.SetGuildHeirsResponse{guild: Proto.guild(guild)}}
    end
  end

  def decline_guild_heir(%V1.DeclineGuildHeirRequest{} = r, ctx) do
    with {:ok, _guild} <- Guilds.decline_heir(r.guild_id, ctx.user.id),
         do: {:ok, %V1.DeclineGuildHeirResponse{}}
  end

  def transfer_ownership(%V1.TransferOwnershipRequest{} = r, ctx) do
    user = Integer.to_string(ctx.user.id)

    with :ok <- Limits.check(:transfer_ownership, ctx.remote_ip, user),
         {:ok, guild} <-
           Guilds.transfer_ownership(r.guild_id, ctx.user.id, r.user_id, r.password) do
      {:ok, %V1.TransferOwnershipResponse{guild: Proto.guild(guild)}}
    end
  end

  # --- Каналы ---

  defp forum_attrs(nil), do: nil

  defp forum_attrs(f) do
    %{
      layout: forum_enum(V1.ForumLayout, f.layout),
      sort: forum_enum(V1.ForumSort, f.sort),
      require_tag: f.require_tag,
      match_all: f.match_all,
      hide_downloads: f.hide_downloads,
      emoji_id: f.default_reaction && f.default_reaction.emoji_id,
      emoji_name: f.default_reaction && f.default_reaction.emoji_name,
      tag_change: tag_change(f.tag_change)
    }
  end

  defp forum_enum(_, value) when is_nil(value) or is_integer(value), do: value
  defp forum_enum(enum, value), do: enum.value(value)

  defp tag_change(nil), do: nil
  defp tag_change({:delete_tag, _} = change), do: change

  defp tag_change({:available_tags, list}),
    do: {:available_tags, Enum.map(list.tags, &forum_tag/1)}

  defp tag_change({action, tag}), do: {action, forum_tag(tag)}

  defp forum_tag(tag) do
    emoji = tag.emoji || %V1.ForumEmoji{}

    %Kitsulan.Threads.ForumTag{
      id: tag.id,
      name: tag.name,
      moderated: tag.moderated,
      emoji_id: emoji.emoji_id,
      emoji_name: emoji.emoji_name
    }
  end

  def create_channel(%V1.CreateChannelRequest{} = r, ctx) do
    attrs = %{
      kind: Proto.channel_kind(r.kind),
      name: r.name,
      parent_id: if(r.parent_id > 0, do: r.parent_id),
      position: r.position,
      topic: r.topic,
      nsfw: r.nsfw,
      slowmode_ms: r.slowmode_ms,
      user_limit: r.user_limit,
      bitrate: r.bitrate,
      e2ee: r.e2ee,
      voice_node: r.voice_node,
      default_auto_archive_minutes: r.default_auto_archive_minutes,
      default_thread_slowmode_ms: r.default_thread_slowmode_ms,
      url: r.url,
      feedback: r.forum != nil and r.forum.feedback,
      forum: forum_attrs(r.forum),
      voice_connection_limit: r.voice_connection_limit,
      overwrites: Enum.map(r.overwrites, &overwrite_attrs/1)
    }

    with {:ok, channel} <- Guilds.create_channel(r.guild_id, ctx.user.id, attrs) do
      {:ok, %V1.CreateChannelResponse{channel: Proto.channel(channel)}}
    end
  end

  def update_channel(%V1.UpdateChannelRequest{} = r, ctx) do
    attrs = %{
      name: r.name,
      topic: r.topic,
      parent_id: r.parent_id,
      position: r.position,
      nsfw: r.nsfw,
      slowmode_ms: r.slowmode_ms,
      user_limit: r.user_limit,
      bitrate: r.bitrate,
      e2ee: r.e2ee,
      voice_node: r.voice_node,
      public_archive:
        r.public_archive && (Proto.public_archive_mode(r.public_archive) || :unknown),
      kind: r.kind && (Proto.channel_kind(r.kind) || :unknown),
      default_auto_archive_minutes: r.default_auto_archive_minutes,
      default_thread_slowmode_ms: r.default_thread_slowmode_ms,
      content_warning: r.content_warning,
      content_warning_text: r.content_warning_text,
      url: r.url,
      forum: forum_attrs(r.forum),
      voice_connection_limit: r.voice_connection_limit
    }

    with {:ok, channel} <- Guilds.update_channel(r.guild_id, ctx.user.id, r.channel_id, attrs) do
      {:ok, %V1.UpdateChannelResponse{channel: Proto.channel(channel)}}
    end
  end

  def delete_channel(%V1.DeleteChannelRequest{} = r, ctx) do
    with {:ok, _} <- Guilds.delete_channel(r.guild_id, ctx.user.id, r.channel_id),
         do: {:ok, %V1.DeleteChannelResponse{}}
  end

  def set_permission_overwrite(%V1.SetPermissionOverwriteRequest{overwrite: nil}, _ctx),
    do: {:error, Error.invalid("overwrite", "переопределение не задано")}

  def set_permission_overwrite(%V1.SetPermissionOverwriteRequest{} = r, ctx) do
    o = r.overwrite

    overwrite = %{
      target: Proto.overwrite_target(o.target),
      target_id: o.target_id,
      allow: o.allow,
      deny: o.deny
    }

    with {:ok, channel} <- Guilds.set_overwrite(r.guild_id, ctx.user.id, r.channel_id, overwrite) do
      {:ok, %V1.SetPermissionOverwriteResponse{channel: Proto.channel(channel)}}
    end
  end

  def replace_permission_overwrites(%V1.ReplacePermissionOverwritesRequest{} = r, ctx) do
    overwrites = Enum.map(r.overwrites, &overwrite_attrs/1)

    with {:ok, channel} <-
           Guilds.replace_overwrites(r.guild_id, ctx.user.id, r.channel_id, overwrites) do
      {:ok, %V1.ReplacePermissionOverwritesResponse{channel: Proto.channel(channel)}}
    end
  end

  def reorder_channels(%V1.ReorderChannelsRequest{} = r, ctx) do
    placements =
      Enum.map(r.placements, fn p ->
        %{
          channel_id: p.channel_id,
          parent_id: if(p.parent_id > 0, do: p.parent_id),
          after_id: if(p.after_id > 0, do: p.after_id)
        }
      end)

    with {:ok, channels} <- Guilds.reorder_channels(r.guild_id, ctx.user.id, placements) do
      {:ok, %V1.ReorderChannelsResponse{channels: Enum.map(channels, &Proto.channel/1)}}
    end
  end

  defp overwrite_attrs(o) do
    %{
      target: Proto.overwrite_target(o.target),
      target_id: o.target_id,
      allow: o.allow,
      deny: o.deny
    }
  end

  def delete_permission_overwrite(%V1.DeletePermissionOverwriteRequest{} = r, ctx) do
    target = Proto.overwrite_target(r.target)

    with {:ok, channel} <-
           Guilds.delete_overwrite(r.guild_id, ctx.user.id, r.channel_id, target, r.target_id) do
      {:ok, %V1.DeletePermissionOverwriteResponse{channel: Proto.channel(channel)}}
    end
  end

  # --- Роли ---

  def create_role(%V1.CreateRoleRequest{} = r, ctx) do
    attrs = %{name: r.name, permissions: r.permissions, color: r.color}

    with {:ok, role} <- Guilds.create_role(r.guild_id, ctx.user.id, attrs) do
      {:ok, %V1.CreateRoleResponse{role: Proto.role(role)}}
    end
  end

  def update_role(%V1.UpdateRoleRequest{} = r, ctx) do
    attrs = %{
      name: r.name,
      permissions: r.permissions,
      color: r.color,
      position: r.position,
      hoist: r.hoist,
      hoist_position: r.hoist_position,
      mentionable: r.mentionable,
      icon_blake3: r.icon_blake3,
      unicode_emoji: r.unicode_emoji
    }

    with {:ok, role} <- Guilds.update_role(r.guild_id, ctx.user.id, r.role_id, attrs) do
      {:ok, %V1.UpdateRoleResponse{role: Proto.role(role)}}
    end
  end

  def delete_role(%V1.DeleteRoleRequest{} = r, ctx) do
    with {:ok, _} <- Guilds.delete_role(r.guild_id, ctx.user.id, r.role_id),
         do: {:ok, %V1.DeleteRoleResponse{}}
  end

  def set_role_hoist_positions(%V1.SetRoleHoistPositionsRequest{} = r, ctx) do
    positions = Enum.map(r.positions, &{&1.role_id, &1.hoist_position})

    with {:ok, roles} <- Guilds.set_role_hoist_positions(r.guild_id, ctx.user.id, positions) do
      {:ok, %V1.SetRoleHoistPositionsResponse{roles: Enum.map(roles, &Proto.role/1)}}
    end
  end

  def reset_role_hoist_positions(%V1.ResetRoleHoistPositionsRequest{} = r, ctx) do
    with {:ok, roles} <- Guilds.set_role_hoist_positions(r.guild_id, ctx.user.id, :reset) do
      {:ok, %V1.ResetRoleHoistPositionsResponse{roles: Enum.map(roles, &Proto.role/1)}}
    end
  end

  def reorder_roles(%V1.ReorderRolesRequest{} = r, ctx) do
    with {:ok, roles} <- Guilds.reorder_roles(r.guild_id, ctx.user.id, r.role_ids) do
      {:ok, %V1.ReorderRolesResponse{roles: Enum.map(roles, &Proto.role/1)}}
    end
  end

  # --- Свои эмодзи (Р292) ---

  def get_expression_metadata(%V1.GetExpressionMetadataRequest{} = r, _ctx) do
    with {:ok, item, allowed} <- Guilds.Expressions.metadata(r.expression) do
      {:ok,
       %V1.GetExpressionMetadataResponse{
         id: item.id,
         guild_id: item.guild_id,
         name: item.name,
         animated: item.animated,
         allow_cloning: allowed
       }}
    end
  end

  def get_expression_source(%V1.GetExpressionSourceRequest{} = r, ctx) do
    with {:ok, guild} <- Guilds.Expressions.source(r.expression, ctx.user.id),
         do: {:ok, %V1.GetExpressionSourceResponse{guild: Proto.guild(guild)}}
  end

  def clone_guild_emoji(%V1.CloneGuildEmojiRequest{} = r, ctx) do
    with {:ok, emoji} <-
           Guilds.clone_expression(r.guild_id, ctx.user.id, {:emoji_id, r.source_emoji_id}),
         do: {:ok, %V1.CloneGuildEmojiResponse{emoji: Proto.guild_emoji(emoji)}}
  end

  def clone_guild_sticker(%V1.CloneGuildStickerRequest{} = r, ctx) do
    with {:ok, sticker} <-
           Guilds.clone_expression(r.guild_id, ctx.user.id, {:sticker_id, r.source_sticker_id}),
         do: {:ok, %V1.CloneGuildStickerResponse{sticker: Proto.guild_sticker(sticker)}}
  end

  def list_guild_emojis(%V1.ListGuildEmojisRequest{} = r, ctx) do
    with {:ok, emojis} <- Guilds.list_emojis(r.guild_id, ctx.user.id) do
      creators = emojis |> Enum.map(& &1.creator_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

      {:ok,
       %V1.ListGuildEmojisResponse{
         emojis: Enum.map(emojis, &Proto.guild_emoji/1),
         users: creators |> Kitsulan.Messages.Store.users() |> Enum.map(&Proto.user/1)
       }}
    end
  end

  def create_guild_emojis(%V1.CreateGuildEmojisRequest{} = r, ctx) do
    items = for e <- r.emojis, do: %{name: e.name, blake3: e.blake3}

    with {:ok, created, failed} <- Guilds.create_emojis(r.guild_id, ctx.user.id, items) do
      {:ok,
       %V1.CreateGuildEmojisResponse{
         created: Enum.map(created, &Proto.guild_emoji/1),
         failed:
           for {name, error} <- failed do
             %V1.GuildEmojiFailure{name: name, error: KitsulanWeb.Connect.error_proto(error)}
           end
       }}
    end
  end

  def update_guild_emoji(%V1.UpdateGuildEmojiRequest{} = r, ctx) do
    with {:ok, emoji} <- Guilds.update_emoji(r.guild_id, ctx.user.id, r.emoji_id, r.name),
         do: {:ok, %V1.UpdateGuildEmojiResponse{emoji: Proto.guild_emoji(emoji)}}
  end

  def delete_guild_emoji(%V1.DeleteGuildEmojiRequest{} = r, ctx) do
    with {:ok, _} <- Guilds.delete_emoji(r.guild_id, ctx.user.id, r.emoji_id),
         do: {:ok, %V1.DeleteGuildEmojiResponse{}}
  end

  # --- Стикеры (Р292) ---

  def list_guild_stickers(%V1.ListGuildStickersRequest{} = r, ctx) do
    with {:ok, stickers} <- Guilds.list_stickers(r.guild_id, ctx.user.id) do
      creators = stickers |> Enum.map(& &1.creator_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

      {:ok,
       %V1.ListGuildStickersResponse{
         stickers: Enum.map(stickers, &Proto.guild_sticker/1),
         users: creators |> Kitsulan.Messages.Store.users() |> Enum.map(&Proto.user/1)
       }}
    end
  end

  def create_guild_sticker(%V1.CreateGuildStickerRequest{} = r, ctx) do
    attrs = %{name: r.name, description: r.description, tags: r.tags, blake3: r.blake3}

    with {:ok, sticker} <- Guilds.create_sticker(r.guild_id, ctx.user.id, attrs),
         do: {:ok, %V1.CreateGuildStickerResponse{sticker: Proto.guild_sticker(sticker)}}
  end

  def update_guild_sticker(%V1.UpdateGuildStickerRequest{} = r, ctx) do
    attrs = %{
      name: r.name,
      description: r.description,
      tags: if(r.replace_tags, do: r.tags)
    }

    with {:ok, sticker} <- Guilds.update_sticker(r.guild_id, ctx.user.id, r.sticker_id, attrs),
         do: {:ok, %V1.UpdateGuildStickerResponse{sticker: Proto.guild_sticker(sticker)}}
  end

  def delete_guild_sticker(%V1.DeleteGuildStickerRequest{} = r, ctx) do
    with {:ok, _} <- Guilds.delete_sticker(r.guild_id, ctx.user.id, r.sticker_id),
         do: {:ok, %V1.DeleteGuildStickerResponse{}}
  end

  # --- Участники ---

  def update_member(%V1.UpdateMemberRequest{} = r, ctx) do
    attrs = %{
      nickname: r.nickname,
      mention_flags: r.mention_flags,
      profile: r.profile && Map.from_struct(r.profile),
      replace_roles: r.replace_roles,
      role_ids: r.role_ids,
      voice_mute: r.voice_mute,
      voice_deaf: r.voice_deaf,
      timeout_until_ms: r.timeout_until_ms,
      timeout_reason: r.timeout_reason
    }

    with {:ok, member} <- Guilds.update_member(r.guild_id, ctx.user.id, r.user_id, attrs) do
      {:ok, %V1.UpdateMemberResponse{member: Proto.member(member, ctx.user.id)}}
    end
  end

  def move_voice_member(%V1.MoveVoiceMemberRequest{} = r, ctx) do
    with {:ok, _} <-
           Guilds.move_voice_member(
             r.guild_id,
             ctx.user.id,
             r.user_id,
             r.channel_id,
             r.connection_id
           ),
         do: {:ok, %V1.MoveVoiceMemberResponse{}}
  end

  def kick_member(%V1.KickMemberRequest{} = r, ctx) do
    with {:ok, _} <- Guilds.kick_member(r.guild_id, ctx.user.id, r.user_id, r.reason),
         do: {:ok, %V1.KickMemberResponse{}}
  end

  def ban_member(%V1.BanMemberRequest{} = r, ctx) do
    opts = %{duration_s: r.duration_s, delete_message_s: r.delete_message_s}

    with {:ok, _} <- Guilds.ban_member(r.guild_id, ctx.user.id, r.user_id, r.reason, opts),
         do: {:ok, %V1.BanMemberResponse{}}
  end

  def unban_member(%V1.UnbanMemberRequest{} = r, ctx) do
    with {:ok, _} <- Guilds.unban_member(r.guild_id, ctx.user.id, r.user_id),
         do: {:ok, %V1.UnbanMemberResponse{}}
  end

  def list_bans(%V1.ListBansRequest{} = r, ctx) do
    with {:ok, %{bans: bans, users: users}} <- Guilds.list_bans(r.guild_id, ctx.user.id) do
      {:ok,
       %V1.ListBansResponse{
         bans: Enum.map(bans, &Proto.ban/1),
         users: Enum.map(users, &Proto.user/1)
       }}
    end
  end

  @join_sources %{
    MEMBER_JOIN_SOURCE_CREATOR: :creator,
    MEMBER_JOIN_SOURCE_INVITE: :invite,
    MEMBER_JOIN_SOURCE_VANITY: :vanity,
    MEMBER_JOIN_SOURCE_HOME: :home,
    MEMBER_JOIN_SOURCE_DIRECTORY: :directory
  }
  @wire_sources Map.new(@join_sources, fn {wire, source} -> {source, wire} end)

  def search_members(%V1.SearchMembersRequest{} = r, ctx) do
    cond do
      Enum.any?(r.join_sources, &(not Map.has_key?(@join_sources, &1))) ->
        {:error, Error.invalid("join_sources", "неизвестный источник вступления")}

      length(r.invite_codes) > 100 or
          Enum.any?(r.invite_codes, &(&1 == "" or byte_size(&1) > 100)) ->
        {:error, Error.invalid("invite_codes", "до 100 кодов по 1–100 байт")}

      true ->
        member_page(r, ctx)
    end
  end

  defp member_page(r, ctx) do
    params = %{
      query: r.query,
      role_ids: r.role_ids,
      join_sources: Enum.map(r.join_sources, &Map.fetch!(@join_sources, &1)),
      invite_codes: r.invite_codes,
      sort: if(r.sort == :MEMBER_SORT_USERNAME, do: :username, else: :joined_at),
      descending: r.descending,
      offset: r.offset,
      limit: r.limit,
      joined_since_ms: r.joined_since_ms,
      joined_until_ms: r.joined_until_ms,
      created_since_ms: r.created_since_ms,
      created_until_ms: r.created_until_ms
    }

    with {:ok, %{rows: rows, total: total}} <-
           Guilds.search_members(r.guild_id, ctx.user.id, params) do
      {:ok,
       %V1.SearchMembersResponse{
         join_info:
           for %{member: m} <- rows, m.join_source != nil do
             %V1.MemberJoinInfo{
               user_id: m.user_id,
               source: Map.fetch!(@wire_sources, m.join_source),
               invite_code: m.source_invite_code || "",
               inviter_id: m.inviter_id || 0
             }
           end,
         members: Enum.map(rows, &Proto.member(&1.member)),
         users: Enum.map(rows, &Proto.user(&1.user)),
         total: total
       }}
    end
  end

  # --- Инвайты ---

  def create_invite(%V1.CreateInviteRequest{} = r, ctx) do
    with {:ok, invite} <-
           Guilds.create_invite(
             r.guild_id,
             ctx.user.id,
             r.channel_id,
             r.expires_in_s,
             r.max_uses,
             r.temporary
           ) do
      {:ok, %V1.CreateInviteResponse{invite: Proto.invite(invite)}}
    end
  end

  def list_invites(%V1.ListInvitesRequest{} = r, ctx) do
    with {:ok, %{invites: invites, users: users}} <-
           Guilds.list_invites(r.guild_id, ctx.user.id, r.channel_id) do
      {:ok,
       %V1.ListInvitesResponse{
         invites: Enum.map(invites, &Proto.invite/1),
         users: Enum.map(users, &Proto.user/1)
       }}
    end
  end

  def revoke_invite(%V1.RevokeInviteRequest{code: code}, ctx) do
    with {:ok, _} <- Guilds.revoke_invite(ctx.user.id, code),
         do: {:ok, %V1.RevokeInviteResponse{}}
  end

  # Свой адрес сообщества (паритет 2.3, Р364).
  def get_vanity_code(%V1.GetVanityCodeRequest{guild_id: guild_id}, ctx) do
    with {:ok, %{code: code, uses: uses}} <- Guilds.vanity(guild_id, ctx.user.id),
         do: {:ok, %V1.GetVanityCodeResponse{code: code || "", uses: uses}}
  end

  def set_vanity_code(%V1.SetVanityCodeRequest{} = r, ctx) do
    with {:ok, guild} <- Guilds.set_vanity(r.guild_id, ctx.user.id, r.code),
         do: {:ok, %V1.SetVanityCodeResponse{code: guild.vanity_code || ""}}
  end

  # Заставка: UNSPECIFIED — не менять.
  defp splash_card_alignment(nil), do: nil
  defp splash_card_alignment(:SPLASH_CARD_ALIGNMENT_UNSPECIFIED), do: nil
  defp splash_card_alignment(:SPLASH_CARD_ALIGNMENT_CENTER), do: :center
  defp splash_card_alignment(:SPLASH_CARD_ALIGNMENT_LEFT), do: :left
  defp splash_card_alignment(:SPLASH_CARD_ALIGNMENT_RIGHT), do: :right
  defp splash_card_alignment(_unknown), do: :unknown

  # Значок и заставка — гостю до входа (Р289): адрес с паспортом на один файл.
  defp public_images(guild), do: Proto.public_images([guild.icon_blake3, guild.splash_blake3])

  def get_invite(%V1.GetInviteRequest{code: code}, _ctx) do
    with {:ok, preview} <- Guilds.get_invite(code) do
      {:ok,
       %V1.GetInviteResponse{
         public_images: public_images(preview.guild),
         invite: Proto.invite(preview.invite),
         preview: %V1.GuildPreview{
           guild: Proto.guild(preview.guild),
           member_count: preview.member_count,
           online_count: preview.online_count,
           channel_kind: Proto.channel_kind_proto(preview.channel_kind)
         },
         inviter: preview.inviter && Proto.user(preview.inviter)
       }}
    end
  end

  def set_invite_visit(r, ctx) do
    with {:ok, _} <- Visit.configure(r.guild_id, ctx.user.id, r.code, r.allow_visit),
         do: {:ok, %V1.SetInviteVisitResponse{}}
  end

  def start_visit(r, ctx) do
    with {:ok, result} <- Visit.start(ctx.user.id, r.code) do
      {:ok, struct!(V1.StartVisitResponse, result)}
    end
  end

  def end_visit(r, ctx) do
    Visit.stop(r.guild_id, ctx.user.id)
    {:ok, %V1.EndVisitResponse{}}
  end

  def join_visit(r, ctx) do
    with {:ok, _} <- Visit.join(r.guild_id, ctx.user.id), do: {:ok, %V1.JoinVisitResponse{}}
  end

  def join_by_invite(%V1.JoinByInviteRequest{code: code}, ctx) do
    with {:ok, guild} <- Guilds.join_by_invite(ctx.user.id, code) do
      {:ok, %V1.JoinByInviteResponse{guild_id: guild.id}}
    end
  end

  def leave_guild(%V1.LeaveGuildRequest{} = r, ctx) do
    with {:ok, applied} <-
           Guilds.leave_guild(r.guild_id, ctx.user.id, r.issued_at_ms, r.delete_my_messages) do
      {:ok, %V1.LeaveGuildResponse{applied: applied}}
    end
  end

  # --- Подписки на новостные каналы (Р359) ---

  def list_incoming_webhooks(%{guild_id: id, channel_id: 0}, ctx) when id > 0 do
    with {:ok, items} <- Guilds.list_incoming_webhooks(id, ctx.user.id),
         do:
           {:ok,
            %V1.ListIncomingWebhooksResponse{
              webhooks: Enum.map(items, &incoming(&1, &1.channel_id))
            }}
  end

  def list_incoming_webhooks(%{guild_id: 0, channel_id: id} = r, ctx) when id > 0 do
    with {:ok, items, _} <- Kitsulan.Webhooks.manage(ctx.user.id, r.channel_id, :list),
         do: {:ok, %V1.ListIncomingWebhooksResponse{webhooks: Enum.map(items, &incoming(&1, id))}}
  end

  def list_incoming_webhooks(_, _),
    do: {:error, Error.invalid("channel_id", "Укажите канал или сообщество")}

  def create_incoming_webhook(r, ctx) do
    with {:ok, item, token} <-
           Kitsulan.Webhooks.manage(ctx.user.id, r.channel_id, :create, 0, r.name),
         do:
           {:ok,
            %V1.CreateIncomingWebhookResponse{webhook: incoming(item, r.channel_id), token: token}}
  end

  def rename_incoming_webhook(r, ctx) do
    with {:ok, _, _} <-
           Kitsulan.Webhooks.manage(ctx.user.id, r.channel_id, :rename, r.webhook_id, r.name),
         do: {:ok, %V1.RenameIncomingWebhookResponse{}}
  end

  def rotate_incoming_webhook(r, ctx) do
    with {:ok, _, token} <-
           Kitsulan.Webhooks.manage(ctx.user.id, r.channel_id, :rotate, r.webhook_id),
         do: {:ok, %V1.RotateIncomingWebhookResponse{token: token}}
  end

  def delete_incoming_webhook(r, ctx) do
    with {:ok, _, _} <- Kitsulan.Webhooks.manage(ctx.user.id, r.channel_id, :delete, r.webhook_id),
         do: {:ok, %V1.DeleteIncomingWebhookResponse{}}
  end

  defp incoming(h, channel),
    do: %V1.IncomingWebhook{webhook_id: h.id, name: h.name, channel_id: channel}

  def follow_channel(%V1.FollowChannelRequest{} = r, ctx) do
    with {:ok, follow} <- News.follow(ctx.user.id, r.channel_id, r.target_channel_id) do
      {:ok, %V1.FollowChannelResponse{follow: Proto.channel_follow(follow)}}
    end
  end

  def list_channel_follows(%V1.ListChannelFollowsRequest{} = r, ctx) do
    with {:ok, follows} <- News.follows(ctx.user.id, r.channel_id) do
      {:ok, %V1.ListChannelFollowsResponse{follows: Enum.map(follows, &Proto.channel_follow/1)}}
    end
  end

  def delete_channel_follow(%V1.DeleteChannelFollowRequest{} = r, ctx) do
    with :ok <- News.unfollow(ctx.user.id, r.channel_id, r.follow_id),
         do: {:ok, %V1.DeleteChannelFollowResponse{}}
  end

  def get_channel_follower_stats(%V1.GetChannelFollowerStatsRequest{} = r, ctx) do
    with {:ok, stats} <- News.stats(ctx.user.id, r.channel_id) do
      {:ok,
       %V1.GetChannelFollowerStatsResponse{
         channel_count: stats.channel_count,
         guild_count: stats.guild_count
       }}
    end
  end

  def list_audit_log(%V1.ListAuditLogRequest{} = r, ctx) do
    params = %{before_id: r.before_id, actor_id: r.actor_id, action: r.action, limit: r.limit}

    with {:ok, %{entries: entries, users: users}} <-
           Guilds.list_audit_log(r.guild_id, ctx.user.id, params) do
      {:ok,
       %V1.ListAuditLogResponse{
         entries: Enum.map(entries, &Proto.audit_entry/1),
         users: Enum.map(users, &Proto.user/1)
       }}
    end
  end

  def explain_permissions(%V1.ExplainPermissionsRequest{} = r, ctx) do
    with {:ok, verdicts} <-
           Guilds.explain_permissions(r.guild_id, ctx.user.id, r.channel_id, r.user_id) do
      {:ok,
       %V1.ExplainPermissionsResponse{
         permissions: Enum.map(verdicts, &Proto.permission_verdict/1)
       }}
    end
  end
end
