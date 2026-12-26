defmodule Kitsulan.Guild.V1.Permission do
  @moduledoc """
  Права: номера битов в масках `Role.permissions`,
  `PermissionOverwrite.allow` и `PermissionOverwrite.deny`.

  Новое право (Р361): закрывает возможность, которая уже была у всех, —
  миграция выдаёт его там, где она была; даёт новую возможность — его не
  выдают, решает администратор сообщества; паритет с Fluxer — по решению
  владельца. Как вводили каждое — `Kitsulan.Guilds.Permissions.introduced/0`.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.Permission",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :PERMISSION_UNSPECIFIED, 0
  field :PERMISSION_ADMINISTRATOR, 1
  field :PERMISSION_VIEW_CHANNEL, 2
  field :PERMISSION_MANAGE_GUILD, 3
  field :PERMISSION_MANAGE_CHANNELS, 4
  field :PERMISSION_MANAGE_ROLES, 5
  field :PERMISSION_CREATE_INVITE, 6
  field :PERMISSION_KICK_MEMBERS, 7
  field :PERMISSION_BAN_MEMBERS, 8
  field :PERMISSION_SEND_MESSAGES, 9
  field :PERMISSION_MANAGE_MESSAGES, 10
  field :PERMISSION_ATTACH_FILES, 11
  field :PERMISSION_READ_HISTORY, 12
  field :PERMISSION_MENTION_EVERYONE, 13
  field :PERMISSION_CHANGE_NICKNAME, 14
  field :PERMISSION_MANAGE_NICKNAMES, 15
  field :PERMISSION_CONNECT, 16
  field :PERMISSION_SPEAK, 17
  field :PERMISSION_MUTE_MEMBERS, 18
  field :PERMISSION_MOVE_MEMBERS, 19
  field :PERMISSION_ADD_REACTIONS, 20
  field :PERMISSION_PIN_MESSAGES, 21
  field :PERMISSION_VIDEO, 22
  field :PERMISSION_STREAM, 23
  field :PERMISSION_USE_VAD, 24
  field :PERMISSION_DEAFEN_MEMBERS, 25
  field :PERMISSION_MANAGE_EXPRESSIONS, 26
  field :PERMISSION_PUBLISH_FILES, 27
  field :PERMISSION_SHARE_TORRENTS, 28
  field :PERMISSION_MANAGE_WEBHOOKS, 29
  field :PERMISSION_MANAGE_THREADS, 30
  field :PERMISSION_CREATE_PUBLIC_THREADS, 31
  field :PERMISSION_CREATE_PRIVATE_THREADS, 32
  field :PERMISSION_SEND_MESSAGES_IN_THREADS, 33
  field :PERMISSION_MODERATE_MEMBERS, 34
  field :PERMISSION_VIEW_AUDIT_LOG, 35
  field :PERMISSION_CHANGE_PROFILE, 36
  field :PERMISSION_USE_ENTRANCE_SOUNDS, 37
  field :PERMISSION_REQUEST_TO_SPEAK, 38
  field :PERMISSION_MANAGE_STAGE, 39
  field :PERMISSION_HOST_BROADCAST, 40
  field :PERMISSION_MODERATE_BROADCAST, 41
end

defmodule Kitsulan.Guild.V1.VerificationLevel do
  @moduledoc """
  Уровень проверки сообщества (Р364), как у Fluxer. Не прошёл —
  `PERMISSION_DENIED` с `ERROR_REASON_ACCOUNT_TOO_NEW` или
  `ERROR_REASON_MEMBERSHIP_TOO_NEW`.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.VerificationLevel",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :VERIFICATION_LEVEL_UNSPECIFIED, 0
  field :VERIFICATION_LEVEL_NONE, 1
  field :VERIFICATION_LEVEL_LOW, 2
  field :VERIFICATION_LEVEL_MEDIUM, 3
  field :VERIFICATION_LEVEL_HIGH, 4
end

defmodule Kitsulan.Guild.V1.SplashCardAlignment do
  @moduledoc """
  Где карточка приглашения на заставке.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.SplashCardAlignment",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :SPLASH_CARD_ALIGNMENT_UNSPECIFIED, 0
  field :SPLASH_CARD_ALIGNMENT_CENTER, 1
  field :SPLASH_CARD_ALIGNMENT_LEFT, 2
  field :SPLASH_CARD_ALIGNMENT_RIGHT, 3
end

defmodule Kitsulan.Guild.V1.ChannelKind do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.ChannelKind",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :CHANNEL_KIND_UNSPECIFIED, 0
  field :CHANNEL_KIND_TEXT, 1
  field :CHANNEL_KIND_VOICE, 2
  field :CHANNEL_KIND_CATEGORY, 3
  field :CHANNEL_KIND_RELEASES, 4
  field :CHANNEL_KIND_NEWS, 5
  field :CHANNEL_KIND_FORUM, 6
  field :CHANNEL_KIND_MEDIA, 7
  field :CHANNEL_KIND_LINK, 8
  field :CHANNEL_KIND_STAGE, 9
  field :CHANNEL_KIND_BROADCAST, 10
end

defmodule Kitsulan.Guild.V1.ForumLayout do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.ForumLayout",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :FORUM_LAYOUT_UNSPECIFIED, 0
  field :FORUM_LAYOUT_LIST, 1
  field :FORUM_LAYOUT_GRID, 2
end

defmodule Kitsulan.Guild.V1.ForumSort do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.ForumSort",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :FORUM_SORT_UNSPECIFIED, 0
  field :FORUM_SORT_CREATION_TIME, 1
end

defmodule Kitsulan.Guild.V1.OverwriteTarget do
  @moduledoc """
  На кого действует переопределение прав канала.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.OverwriteTarget",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :OVERWRITE_TARGET_UNSPECIFIED, 0
  field :OVERWRITE_TARGET_ROLE, 1
  field :OVERWRITE_TARGET_MEMBER, 2
end

defmodule Kitsulan.Guild.V1.PublicArchiveMode do
  @moduledoc """
  Как включить публичный архив (Р47); решает `manage_guild`.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.PublicArchiveMode",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :PUBLIC_ARCHIVE_MODE_UNSPECIFIED, 0
  field :PUBLIC_ARCHIVE_MODE_OFF, 1
  field :PUBLIC_ARCHIVE_MODE_WHOLE_HISTORY, 2
  field :PUBLIC_ARCHIVE_MODE_FROM_NOW, 3
end

defmodule Kitsulan.Guild.V1.AuditAction do
  @moduledoc """
  Вид действия в журнале сообщества. Номера — как у Fluxer.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.AuditAction",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :AUDIT_ACTION_UNSPECIFIED, 0
  field :AUDIT_ACTION_GUILD_UPDATE, 1
  field :AUDIT_ACTION_CHANNEL_CREATE, 10
  field :AUDIT_ACTION_CHANNEL_UPDATE, 11
  field :AUDIT_ACTION_CHANNEL_DELETE, 12
  field :AUDIT_ACTION_CHANNEL_OVERWRITE_CREATE, 13
  field :AUDIT_ACTION_CHANNEL_OVERWRITE_UPDATE, 14
  field :AUDIT_ACTION_CHANNEL_OVERWRITE_DELETE, 15
  field :AUDIT_ACTION_MEMBER_KICK, 20
  field :AUDIT_ACTION_MEMBER_BAN_ADD, 22
  field :AUDIT_ACTION_MEMBER_BAN_REMOVE, 23
  field :AUDIT_ACTION_MEMBER_UPDATE, 24
  field :AUDIT_ACTION_MEMBER_ROLE_UPDATE, 25
  field :AUDIT_ACTION_MEMBER_MOVE, 26
  field :AUDIT_ACTION_MEMBER_DISCONNECT, 27
  field :AUDIT_ACTION_ROLE_CREATE, 30
  field :AUDIT_ACTION_ROLE_UPDATE, 31
  field :AUDIT_ACTION_ROLE_DELETE, 32
  field :AUDIT_ACTION_INVITE_CREATE, 40
  field :AUDIT_ACTION_INVITE_DELETE, 42
  field :AUDIT_ACTION_WEBHOOK_CREATE, 50
  field :AUDIT_ACTION_WEBHOOK_UPDATE, 51
  field :AUDIT_ACTION_WEBHOOK_DELETE, 52
  field :AUDIT_ACTION_EMOJI_CREATE, 60
  field :AUDIT_ACTION_EMOJI_UPDATE, 61
  field :AUDIT_ACTION_EMOJI_DELETE, 62
  field :AUDIT_ACTION_MESSAGE_DELETE, 72
  field :AUDIT_ACTION_MESSAGE_BULK_DELETE, 73
  field :AUDIT_ACTION_MESSAGE_PIN, 74
  field :AUDIT_ACTION_MESSAGE_UNPIN, 75
  field :AUDIT_ACTION_STICKER_CREATE, 90
  field :AUDIT_ACTION_STICKER_UPDATE, 91
  field :AUDIT_ACTION_STICKER_DELETE, 92
  field :AUDIT_ACTION_THREAD_CREATE, 110
  field :AUDIT_ACTION_THREAD_UPDATE, 111
  field :AUDIT_ACTION_THREAD_DELETE, 112
end

defmodule Kitsulan.Guild.V1.PermissionSource do
  @moduledoc """
  Что решило право.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.PermissionSource",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :PERMISSION_SOURCE_UNSPECIFIED, 0
  field :PERMISSION_SOURCE_OWNER, 1
  field :PERMISSION_SOURCE_ADMINISTRATOR, 2
  field :PERMISSION_SOURCE_ROLE, 3
  field :PERMISSION_SOURCE_NO_ROLE, 4
  field :PERMISSION_SOURCE_CHANNEL_EVERYONE, 5
  field :PERMISSION_SOURCE_CHANNEL_ROLE, 6
  field :PERMISSION_SOURCE_CHANNEL_MEMBER, 7
  field :PERMISSION_SOURCE_NO_VIEW, 8
  field :PERMISSION_SOURCE_TIMED_OUT, 9
  field :PERMISSION_SOURCE_SECOND_FACTOR_REQUIRED, 10
end

defmodule Kitsulan.Guild.V1.MemberSort do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.MemberSort",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :MEMBER_SORT_UNSPECIFIED, 0
  field :MEMBER_SORT_JOINED_AT, 1
  field :MEMBER_SORT_USERNAME, 2
end

defmodule Kitsulan.Guild.V1.MemberJoinSource do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.guild.v1.MemberJoinSource",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :MEMBER_JOIN_SOURCE_UNSPECIFIED, 0
  field :MEMBER_JOIN_SOURCE_CREATOR, 1
  field :MEMBER_JOIN_SOURCE_INVITE, 2
  field :MEMBER_JOIN_SOURCE_VANITY, 3
  field :MEMBER_JOIN_SOURCE_HOME, 4
  field :MEMBER_JOIN_SOURCE_DIRECTORY, 5
end

defmodule Kitsulan.Guild.V1.Guild do
  use Protobuf,
    full_name: "kitsulan.guild.v1.Guild",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :name, 2, type: :string
  field :description, 3, type: :string
  field :icon_blake3, 4, type: :bytes, json_name: "iconBlake3"
  field :owner_id, 5, type: :fixed64, json_name: "ownerId"

  field :default_notification_level, 6,
    type: Kitsulan.Settings.V1.NotificationLevel,
    json_name: "defaultNotificationLevel",
    enum: true

  field :invites_paused, 7, type: :bool, json_name: "invitesPaused"
  field :join_from_home, 8, type: :bool, json_name: "joinFromHome"
  field :heir_ids, 9, repeated: true, type: :fixed64, json_name: "heirIds"
  field :inherit_after_days, 10, type: :uint32, json_name: "inheritAfterDays"
  field :banner_blake3, 11, type: :bytes, json_name: "bannerBlake3"
  field :banner_width, 12, type: :uint32, json_name: "bannerWidth"
  field :banner_height, 13, type: :uint32, json_name: "bannerHeight"
  field :detached_banner, 14, type: :bool, json_name: "detachedBanner"
  field :splash_blake3, 15, type: :bytes, json_name: "splashBlake3"
  field :splash_width, 16, type: :uint32, json_name: "splashWidth"
  field :splash_height, 17, type: :uint32, json_name: "splashHeight"

  field :splash_card_alignment, 18,
    type: Kitsulan.Guild.V1.SplashCardAlignment,
    json_name: "splashCardAlignment",
    enum: true

  field :embed_splash_blake3, 19, type: :bytes, json_name: "embedSplashBlake3"
  field :embed_splash_width, 20, type: :uint32, json_name: "embedSplashWidth"
  field :embed_splash_height, 21, type: :uint32, json_name: "embedSplashHeight"
  field :system_channel_id, 22, type: :fixed64, json_name: "systemChannelId"
  field :suppress_join_notices, 23, type: :bool, json_name: "suppressJoinNotices"
  field :afk_channel_id, 24, type: :fixed64, json_name: "afkChannelId"
  field :afk_timeout_s, 25, type: :uint32, json_name: "afkTimeoutS"
  field :hide_owner_crown, 26, type: :bool, json_name: "hideOwnerCrown"
  field :flexible_channel_names, 27, type: :bool, json_name: "flexibleChannelNames"

  field :verification_level, 28,
    type: Kitsulan.Guild.V1.VerificationLevel,
    json_name: "verificationLevel",
    enum: true

  field :nsfw, 29, type: :bool
  field :content_warning, 30, type: :bool, json_name: "contentWarning"
  field :content_warning_text, 31, type: :string, json_name: "contentWarningText"
  field :member_dms_disabled, 32, type: :bool, json_name: "memberDmsDisabled"
  field :vanity_code, 33, type: :string, json_name: "vanityCode"
  field :second_factor_required, 34, type: :bool, json_name: "secondFactorRequired"
  field :allow_emoji_cloning, 35, type: :bool, json_name: "allowEmojiCloning"
  field :allow_sticker_cloning, 36, type: :bool, json_name: "allowStickerCloning"
  field :explicit_content_filter, 37, type: :uint32, json_name: "explicitContentFilter"
  field :visits_enabled, 38, type: :bool, json_name: "visitsEnabled"
  field :visiting, 39, type: :bool
  field :message_history_cutoff_ms, 40, type: :int64, json_name: "messageHistoryCutoffMs"
  field :media_filter_required, 41, type: :bool, json_name: "mediaFilterRequired"
  field :media_filter_mode, 42, type: :string, json_name: "mediaFilterMode"
end

defmodule Kitsulan.Guild.V1.ForumEmoji do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ForumEmoji",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :emoji_id, 1, type: :fixed64, json_name: "emojiId"
  field :emoji_name, 2, type: :string, json_name: "emojiName"
end

defmodule Kitsulan.Guild.V1.ForumTag do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ForumTag",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :name, 2, type: :string
  field :moderated, 3, type: :bool
  field :emoji, 4, type: Kitsulan.Guild.V1.ForumEmoji
end

defmodule Kitsulan.Guild.V1.ForumTags do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ForumTags",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :tags, 1, repeated: true, type: Kitsulan.Guild.V1.ForumTag
end

defmodule Kitsulan.Guild.V1.ForumSettings do
  @moduledoc """
  В UpdateChannel изменяются только заданные поля. Пустой ForumEmoji сбрасывает реакцию.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.ForumSettings",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :tag_change, 0

  field :feedback, 11, type: :bool
  field :layout, 1, proto3_optional: true, type: Kitsulan.Guild.V1.ForumLayout, enum: true
  field :sort, 2, proto3_optional: true, type: Kitsulan.Guild.V1.ForumSort, enum: true
  field :match_all, 3, proto3_optional: true, type: :bool, json_name: "matchAll"
  field :require_tag, 4, proto3_optional: true, type: :bool, json_name: "requireTag"
  field :hide_downloads, 5, proto3_optional: true, type: :bool, json_name: "hideDownloads"
  field :default_reaction, 6, type: Kitsulan.Guild.V1.ForumEmoji, json_name: "defaultReaction"

  field :available_tags, 7,
    type: Kitsulan.Guild.V1.ForumTags,
    json_name: "availableTags",
    oneof: 0

  field :add_tag, 8, type: Kitsulan.Guild.V1.ForumTag, json_name: "addTag", oneof: 0
  field :update_tag, 9, type: Kitsulan.Guild.V1.ForumTag, json_name: "updateTag", oneof: 0
  field :delete_tag, 10, type: :fixed64, json_name: "deleteTag", oneof: 0
end

defmodule Kitsulan.Guild.V1.PermissionOverwrite do
  @moduledoc """
  Переопределение прав в канале для роли или участника.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.PermissionOverwrite",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :target, 1, type: Kitsulan.Guild.V1.OverwriteTarget, enum: true
  field :target_id, 2, type: :fixed64, json_name: "targetId"
  field :allow, 3, type: :fixed64
  field :deny, 4, type: :fixed64
end

defmodule Kitsulan.Guild.V1.Channel do
  use Protobuf,
    full_name: "kitsulan.guild.v1.Channel",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :parent_id, 3, type: :fixed64, json_name: "parentId"
  field :kind, 4, type: Kitsulan.Guild.V1.ChannelKind, enum: true
  field :name, 5, type: :string
  field :topic, 6, type: :string
  field :position, 7, type: :uint32
  field :overwrites, 8, repeated: true, type: Kitsulan.Guild.V1.PermissionOverwrite
  field :public_archive, 9, type: Kitsulan.Guild.V1.PublicArchive, json_name: "publicArchive"
  field :nsfw, 10, type: :bool
  field :slowmode_ms, 11, type: :uint32, json_name: "slowmodeMs"
  field :user_limit, 12, type: :uint32, json_name: "userLimit"
  field :bitrate, 13, type: :uint32
  field :e2ee, 14, type: :bool
  field :voice_node, 15, type: :fixed64, json_name: "voiceNode"
  field :default_auto_archive_minutes, 16, type: :uint32, json_name: "defaultAutoArchiveMinutes"
  field :default_thread_slowmode_ms, 17, type: :uint32, json_name: "defaultThreadSlowmodeMs"
  field :content_warning, 18, type: :bool, json_name: "contentWarning"
  field :content_warning_text, 19, type: :string, json_name: "contentWarningText"
  field :voice_connection_limit, 20, type: :uint32, json_name: "voiceConnectionLimit"
  field :forum, 21, type: Kitsulan.Guild.V1.ForumSettings
  field :url, 22, type: :string
end

defmodule Kitsulan.Guild.V1.PublicArchive do
  use Protobuf,
    full_name: "kitsulan.guild.v1.PublicArchive",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :enabled, 1, type: :bool
  field :since_ms, 2, type: :int64, json_name: "sinceMs"
end

defmodule Kitsulan.Guild.V1.Role do
  @moduledoc """
  Роль. У каждой гильдии есть роль @everyone с `role_id == guild_id`:
  её права получает каждый участник.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.Role",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :role_id, 1, type: :fixed64, json_name: "roleId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :name, 3, type: :string
  field :color, 4, type: :fixed32
  field :position, 5, type: :uint32
  field :permissions, 6, type: :fixed64
  field :hoist, 7, type: :bool
  field :mentionable, 8, type: :bool
  field :icon_blake3, 9, type: :bytes, json_name: "iconBlake3"
  field :unicode_emoji, 10, type: :string, json_name: "unicodeEmoji"
  field :hoist_position, 11, proto3_optional: true, type: :uint32, json_name: "hoistPosition"
  field :bot_id, 12, type: :fixed64, json_name: "botId"
end

defmodule Kitsulan.Guild.V1.GuildEmoji do
  @moduledoc """
  Свой эмодзи сообщества (Р292). Им пользуется в любом канале и в личных
  всякий, кто состоит в сообществе (Р61); в тексте — `<:name:id>`, у
  анимированного — `<a:name:id>`. Картинка — `GET /emojis/{id}` ядра:
  переадресация на файл с паспортом на этот файл.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.GuildEmoji",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :emoji_id, 1, type: :fixed64, json_name: "emojiId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :name, 3, type: :string
  field :blake3, 4, type: :bytes
  field :animated, 5, type: :bool
  field :creator_id, 6, type: :fixed64, json_name: "creatorId"
end

defmodule Kitsulan.Guild.V1.GuildSticker do
  @moduledoc """
  Стикер сообщества (Р292). Его, как и свои эмодзи, шлёт в любой канал и в
  личные всякий, кто состоит в сообществе (Р61). Картинка — `GET
  /stickers/{id}` ядра: переадресация на файл с паспортом на этот файл.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.GuildSticker",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sticker_id, 1, type: :fixed64, json_name: "stickerId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :name, 3, type: :string
  field :description, 4, type: :string
  field :tags, 5, repeated: true, type: :string
  field :blake3, 6, type: :bytes
  field :animated, 7, type: :bool
  field :creator_id, 8, type: :fixed64, json_name: "creatorId"
end

defmodule Kitsulan.Guild.V1.Member do
  use Protobuf,
    full_name: "kitsulan.guild.v1.Member",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
  field :nickname, 3, type: :string
  field :role_ids, 4, repeated: true, type: :fixed64, json_name: "roleIds"
  field :joined_at_ms, 5, type: :int64, json_name: "joinedAtMs"
  field :voice_mute, 6, type: :bool, json_name: "voiceMute"
  field :voice_deaf, 7, type: :bool, json_name: "voiceDeaf"
  field :timeout_until_ms, 8, type: :int64, json_name: "timeoutUntilMs"
  field :avatar_blake3, 9, type: :bytes, json_name: "avatarBlake3"
  field :banner_blake3, 10, type: :bytes, json_name: "bannerBlake3"
  field :profile_flags, 11, type: :uint32, json_name: "profileFlags"
  field :mention_flags, 12, type: :uint32, json_name: "mentionFlags"
end

defmodule Kitsulan.Guild.V1.Invite do
  use Protobuf,
    full_name: "kitsulan.guild.v1.Invite",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :channel_id, 3, type: :fixed64, json_name: "channelId"
  field :inviter_id, 4, type: :fixed64, json_name: "inviterId"
  field :expires_at_ms, 5, type: :int64, json_name: "expiresAtMs"
  field :max_uses, 6, type: :uint32, json_name: "maxUses"
  field :uses, 7, type: :uint32
  field :created_at_ms, 8, type: :int64, json_name: "createdAtMs"
  field :temporary, 9, type: :bool
  field :allow_visit, 10, type: :bool, json_name: "allowVisit"
end

defmodule Kitsulan.Guild.V1.GuildPreview do
  @moduledoc """
  То, что видно по инвайту до вступления.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.GuildPreview",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
  field :member_count, 2, type: :uint32, json_name: "memberCount"
  field :online_count, 3, type: :uint32, json_name: "onlineCount"

  field :channel_kind, 4,
    type: Kitsulan.Guild.V1.ChannelKind,
    json_name: "channelKind",
    enum: true
end

defmodule Kitsulan.Guild.V1.ListAuditLogRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListAuditLogRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :before_id, 2, type: :fixed64, json_name: "beforeId"
  field :actor_id, 3, type: :fixed64, json_name: "actorId"
  field :action, 4, type: Kitsulan.Guild.V1.AuditAction, enum: true
  field :limit, 5, type: :uint32
end

defmodule Kitsulan.Guild.V1.ListAuditLogResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListAuditLogResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :entries, 1, repeated: true, type: Kitsulan.Guild.V1.AuditEntry
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Guild.V1.AuditEntry do
  use Protobuf,
    full_name: "kitsulan.guild.v1.AuditEntry",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :entry_id, 1, type: :fixed64, json_name: "entryId"
  field :action, 2, type: Kitsulan.Guild.V1.AuditAction, enum: true
  field :actor_id, 3, type: :fixed64, json_name: "actorId"
  field :target_id, 4, type: :fixed64, json_name: "targetId"
  field :target_name, 5, type: :string, json_name: "targetName"
  field :reason, 6, type: :string
  field :changes, 7, repeated: true, type: Kitsulan.Guild.V1.AuditChange
  field :options, 8, type: Kitsulan.Guild.V1.AuditOptions
end

defmodule Kitsulan.Guild.V1.AuditChange do
  @moduledoc """
  Изменение поля: «было → стало».
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.AuditChange",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :key, 1, type: :string
  field :old_json, 2, type: :string, json_name: "oldJson"
  field :new_json, 3, type: :string, json_name: "newJson"
end

defmodule Kitsulan.Guild.V1.AuditOptions do
  @moduledoc """
  Подробности записи: что из них есть, зависит от вида.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.AuditOptions",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :count, 2, type: :uint32
  field :delete_message_s, 3, type: :uint32, json_name: "deleteMessageS"
  field :message_id, 4, type: :fixed64, json_name: "messageId"

  field :channel_kind, 5,
    type: Kitsulan.Guild.V1.ChannelKind,
    json_name: "channelKind",
    enum: true

  field :overwrite_target, 6,
    type: Kitsulan.Guild.V1.OverwriteTarget,
    json_name: "overwriteTarget",
    enum: true

  field :overwrite_target_id, 7, type: :fixed64, json_name: "overwriteTargetId"
  field :role_name, 8, type: :string, json_name: "roleName"
  field :invite_code, 9, type: :string, json_name: "inviteCode"
  field :inviter_id, 10, type: :fixed64, json_name: "inviterId"
  field :expires_in_s, 11, type: :uint32, json_name: "expiresInS"
  field :max_uses, 12, type: :uint32, json_name: "maxUses"
  field :temporary, 13, type: :bool
  field :private_thread, 14, type: :bool, json_name: "privateThread"
  field :incoming_webhook, 15, type: :bool, json_name: "incomingWebhook"
  field :webhook_url_rotated, 16, type: :bool, json_name: "webhookUrlRotated"
end

defmodule Kitsulan.Guild.V1.ExplainPermissionsRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ExplainPermissionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :user_id, 3, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Guild.V1.ExplainPermissionsResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ExplainPermissionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :permissions, 1, repeated: true, type: Kitsulan.Guild.V1.PermissionVerdict
end

defmodule Kitsulan.Guild.V1.PermissionVerdict do
  use Protobuf,
    full_name: "kitsulan.guild.v1.PermissionVerdict",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :permission, 1, type: Kitsulan.Guild.V1.Permission, enum: true
  field :allowed, 2, type: :bool
  field :source, 3, type: Kitsulan.Guild.V1.PermissionSource, enum: true
  field :source_id, 4, type: :fixed64, json_name: "sourceId"
  field :source_channel_id, 5, type: :fixed64, json_name: "sourceChannelId"
end

defmodule Kitsulan.Guild.V1.ChannelFollow do
  @moduledoc """
  Подписка канала-получателя на новостной канал (Р359). Имена и значок
  источника — нынешние.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.ChannelFollow",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :follow_id, 1, type: :fixed64, json_name: "followId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :channel_id, 3, type: :fixed64, json_name: "channelId"
  field :source_guild_id, 4, type: :fixed64, json_name: "sourceGuildId"
  field :source_channel_id, 5, type: :fixed64, json_name: "sourceChannelId"
  field :source_guild_name, 6, type: :string, json_name: "sourceGuildName"
  field :source_channel_name, 7, type: :string, json_name: "sourceChannelName"
  field :source_guild_icon_blake3, 8, type: :bytes, json_name: "sourceGuildIconBlake3"
  field :creator_id, 9, type: :fixed64, json_name: "creatorId"
  field :created_at_ms, 10, type: :int64, json_name: "createdAtMs"
end

defmodule Kitsulan.Guild.V1.FollowChannelRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.FollowChannelRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :target_channel_id, 2, type: :fixed64, json_name: "targetChannelId"
end

defmodule Kitsulan.Guild.V1.FollowChannelResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.FollowChannelResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :follow, 1, type: Kitsulan.Guild.V1.ChannelFollow
end

defmodule Kitsulan.Guild.V1.ListChannelFollowsRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListChannelFollowsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Guild.V1.ListChannelFollowsResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListChannelFollowsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :follows, 1, repeated: true, type: Kitsulan.Guild.V1.ChannelFollow
end

defmodule Kitsulan.Guild.V1.DeleteChannelFollowRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteChannelFollowRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :follow_id, 2, type: :fixed64, json_name: "followId"
end

defmodule Kitsulan.Guild.V1.DeleteChannelFollowResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteChannelFollowResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.GetChannelFollowerStatsRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetChannelFollowerStatsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Guild.V1.GetChannelFollowerStatsResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetChannelFollowerStatsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_count, 1, type: :uint32, json_name: "channelCount"
  field :guild_count, 2, type: :uint32, json_name: "guildCount"
end

defmodule Kitsulan.Guild.V1.CreateGuildRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateGuildRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :name, 1, type: :string
  field :icon_blake3, 2, type: :bytes, json_name: "iconBlake3"

  field :initial_channels, 3,
    repeated: true,
    type: Kitsulan.Guild.V1.InitialChannel,
    json_name: "initialChannels"

  field :template, 4, type: Kitsulan.Guild.V1.GuildTemplate
end

defmodule Kitsulan.Guild.V1.GuildTemplate do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GuildTemplate",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :everyone_permissions, 1,
    proto3_optional: true,
    type: :fixed64,
    json_name: "everyonePermissions"

  field :roles, 2, repeated: true, type: Kitsulan.Guild.V1.TemplateRole
  field :channels, 3, repeated: true, type: Kitsulan.Guild.V1.TemplateChannel

  field :verification_level, 4,
    proto3_optional: true,
    type: Kitsulan.Guild.V1.VerificationLevel,
    json_name: "verificationLevel",
    enum: true

  field :default_notification_level, 5,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.NotificationLevel,
    json_name: "defaultNotificationLevel",
    enum: true

  field :explicit_content_filter, 6, type: :uint32, json_name: "explicitContentFilter"
  field :system_channel, 7, type: :uint32, json_name: "systemChannel"
  field :afk_channel, 8, type: :uint32, json_name: "afkChannel"
  field :afk_timeout_s, 9, proto3_optional: true, type: :uint32, json_name: "afkTimeoutS"
  field :suppress_join_notices, 10, type: :bool, json_name: "suppressJoinNotices"
end

defmodule Kitsulan.Guild.V1.TemplateRole do
  use Protobuf,
    full_name: "kitsulan.guild.v1.TemplateRole",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :name, 1, type: :string
  field :permissions, 2, type: :fixed64
  field :color, 3, type: :uint32
  field :hoist, 4, type: :bool
  field :mentionable, 5, type: :bool
end

defmodule Kitsulan.Guild.V1.TemplateChannel do
  use Protobuf,
    full_name: "kitsulan.guild.v1.TemplateChannel",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :kind, 1, type: Kitsulan.Guild.V1.ChannelKind, enum: true
  field :name, 2, type: :string
  field :parent, 3, type: :uint32
  field :topic, 4, type: :string
  field :nsfw, 5, type: :bool
  field :slowmode_ms, 6, type: :uint32, json_name: "slowmodeMs"
  field :bitrate, 7, type: :uint32
  field :user_limit, 8, type: :uint32, json_name: "userLimit"
  field :overwrites, 9, repeated: true, type: Kitsulan.Guild.V1.TemplateOverwrite
  field :forum, 10, type: Kitsulan.Guild.V1.ForumSettings
  field :default_auto_archive_minutes, 11, type: :uint32, json_name: "defaultAutoArchiveMinutes"
  field :default_thread_slowmode_ms, 12, type: :uint32, json_name: "defaultThreadSlowmodeMs"
  field :url, 13, type: :string
end

defmodule Kitsulan.Guild.V1.TemplateOverwrite do
  use Protobuf,
    full_name: "kitsulan.guild.v1.TemplateOverwrite",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :role, 1, type: :uint32
  field :allow, 2, type: :fixed64
  field :deny, 3, type: :fixed64
end

defmodule Kitsulan.Guild.V1.InitialChannel do
  @moduledoc """
  Канал, который создаётся вместе с гильдией.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.InitialChannel",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :kind, 1, type: Kitsulan.Guild.V1.ChannelKind, enum: true
  field :name, 2, type: :string
  field :parent, 3, type: :uint32
  field :url, 4, type: :string
end

defmodule Kitsulan.Guild.V1.CreateGuildResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateGuildResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
end

defmodule Kitsulan.Guild.V1.UpdateGuildRequest do
  @moduledoc """
  Незаданное поле не меняется.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateGuildRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :name, 2, proto3_optional: true, type: :string
  field :description, 3, proto3_optional: true, type: :string
  field :icon_blake3, 4, proto3_optional: true, type: :bytes, json_name: "iconBlake3"

  field :default_notification_level, 5,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.NotificationLevel,
    json_name: "defaultNotificationLevel",
    enum: true

  field :invites_paused, 6, proto3_optional: true, type: :bool, json_name: "invitesPaused"
  field :join_from_home, 7, proto3_optional: true, type: :bool, json_name: "joinFromHome"
  field :banner_blake3, 8, proto3_optional: true, type: :bytes, json_name: "bannerBlake3"
  field :splash_blake3, 9, proto3_optional: true, type: :bytes, json_name: "splashBlake3"

  field :embed_splash_blake3, 10,
    proto3_optional: true,
    type: :bytes,
    json_name: "embedSplashBlake3"

  field :detached_banner, 11, proto3_optional: true, type: :bool, json_name: "detachedBanner"

  field :splash_card_alignment, 12,
    proto3_optional: true,
    type: Kitsulan.Guild.V1.SplashCardAlignment,
    json_name: "splashCardAlignment",
    enum: true

  field :system_channel_id, 13,
    proto3_optional: true,
    type: :fixed64,
    json_name: "systemChannelId"

  field :suppress_join_notices, 14,
    proto3_optional: true,
    type: :bool,
    json_name: "suppressJoinNotices"

  field :afk_channel_id, 15, proto3_optional: true, type: :fixed64, json_name: "afkChannelId"
  field :afk_timeout_s, 16, proto3_optional: true, type: :uint32, json_name: "afkTimeoutS"
  field :hide_owner_crown, 17, proto3_optional: true, type: :bool, json_name: "hideOwnerCrown"

  field :flexible_channel_names, 18,
    proto3_optional: true,
    type: :bool,
    json_name: "flexibleChannelNames"

  field :verification_level, 19,
    proto3_optional: true,
    type: Kitsulan.Guild.V1.VerificationLevel,
    json_name: "verificationLevel",
    enum: true

  field :nsfw, 20, proto3_optional: true, type: :bool
  field :content_warning, 21, proto3_optional: true, type: :bool, json_name: "contentWarning"

  field :content_warning_text, 22,
    proto3_optional: true,
    type: :string,
    json_name: "contentWarningText"

  field :member_dms_disabled, 23,
    proto3_optional: true,
    type: :bool,
    json_name: "memberDmsDisabled"

  field :allow_emoji_cloning, 24,
    proto3_optional: true,
    type: :bool,
    json_name: "allowEmojiCloning"

  field :allow_sticker_cloning, 25,
    proto3_optional: true,
    type: :bool,
    json_name: "allowStickerCloning"

  field :visits_enabled, 26, proto3_optional: true, type: :bool, json_name: "visitsEnabled"

  field :message_history_cutoff_ms, 27,
    proto3_optional: true,
    type: :int64,
    json_name: "messageHistoryCutoffMs"

  field :explicit_content_filter, 28,
    proto3_optional: true,
    type: :uint32,
    json_name: "explicitContentFilter"
end

defmodule Kitsulan.Guild.V1.UpdateGuildResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateGuildResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
end

defmodule Kitsulan.Guild.V1.UpdateGuildLobbyRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateGuildLobbyRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :expected_version, 2, type: :uint64, json_name: "expectedVersion"
  field :page, 3, type: Kitsulan.Page.V1.Page
end

defmodule Kitsulan.Guild.V1.UpdateGuildLobbyResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateGuildLobbyResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :version, 1, type: :uint64
  field :page, 2, type: Kitsulan.Page.V1.Page
end

defmodule Kitsulan.Guild.V1.GuildLobbyState do
  @moduledoc """
  Лобби и его версия: подробность отказа `UpdateGuildLobby`.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.GuildLobbyState",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :version, 1, type: :uint64
  field :page, 2, type: Kitsulan.Page.V1.Page
end

defmodule Kitsulan.Guild.V1.DeleteGuildRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteGuildRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.DeleteGuildResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteGuildResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.TransferOwnershipRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.TransferOwnershipRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
  field :password, 3, type: :string
end

defmodule Kitsulan.Guild.V1.TransferOwnershipResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.TransferOwnershipResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
end

defmodule Kitsulan.Guild.V1.SetSecondFactorRequiredRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetSecondFactorRequiredRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :confirmation, 0

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :required, 2, type: :bool
  field :password, 3, type: :string, oneof: 0
  field :passkey, 4, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
end

defmodule Kitsulan.Guild.V1.SetSecondFactorRequiredResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetSecondFactorRequiredResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
end

defmodule Kitsulan.Guild.V1.SetGuildHeirsRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetGuildHeirsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :heir_ids, 2, repeated: true, type: :fixed64, json_name: "heirIds"
  field :inherit_after_days, 3, type: :uint32, json_name: "inheritAfterDays"
end

defmodule Kitsulan.Guild.V1.SetGuildHeirsResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetGuildHeirsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
end

defmodule Kitsulan.Guild.V1.DeclineGuildHeirRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeclineGuildHeirRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.DeclineGuildHeirResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeclineGuildHeirResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.CreateChannelRequest do
  @moduledoc """
  Канал создаётся сразу целиком: закрытый канал ни мгновения не бывает
  открытым.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateChannelRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :kind, 2, type: Kitsulan.Guild.V1.ChannelKind, enum: true
  field :name, 3, type: :string
  field :parent_id, 4, type: :fixed64, json_name: "parentId"
  field :position, 5, proto3_optional: true, type: :uint32
  field :topic, 6, type: :string
  field :nsfw, 7, type: :bool
  field :slowmode_ms, 8, type: :uint32, json_name: "slowmodeMs"
  field :overwrites, 9, repeated: true, type: Kitsulan.Guild.V1.PermissionOverwrite
  field :user_limit, 10, type: :uint32, json_name: "userLimit"
  field :bitrate, 11, type: :uint32
  field :e2ee, 12, type: :bool
  field :voice_node, 13, type: :fixed64, json_name: "voiceNode"
  field :default_auto_archive_minutes, 14, type: :uint32, json_name: "defaultAutoArchiveMinutes"
  field :default_thread_slowmode_ms, 15, type: :uint32, json_name: "defaultThreadSlowmodeMs"
  field :voice_connection_limit, 16, type: :uint32, json_name: "voiceConnectionLimit"
  field :forum, 17, type: Kitsulan.Guild.V1.ForumSettings
  field :url, 18, type: :string
end

defmodule Kitsulan.Guild.V1.CreateChannelResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateChannelResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Guild.V1.Channel
end

defmodule Kitsulan.Guild.V1.UpdateChannelRequest do
  @moduledoc """
  Незаданное поле не меняется.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateChannelRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :name, 3, proto3_optional: true, type: :string
  field :topic, 4, proto3_optional: true, type: :string
  field :parent_id, 5, proto3_optional: true, type: :fixed64, json_name: "parentId"
  field :position, 6, proto3_optional: true, type: :uint32
  field :nsfw, 7, proto3_optional: true, type: :bool
  field :slowmode_ms, 8, proto3_optional: true, type: :uint32, json_name: "slowmodeMs"

  field :public_archive, 9,
    proto3_optional: true,
    type: Kitsulan.Guild.V1.PublicArchiveMode,
    json_name: "publicArchive",
    enum: true

  field :user_limit, 10, proto3_optional: true, type: :uint32, json_name: "userLimit"
  field :bitrate, 11, proto3_optional: true, type: :uint32
  field :e2ee, 12, proto3_optional: true, type: :bool
  field :voice_node, 13, proto3_optional: true, type: :fixed64, json_name: "voiceNode"
  field :kind, 14, proto3_optional: true, type: Kitsulan.Guild.V1.ChannelKind, enum: true

  field :default_auto_archive_minutes, 15,
    proto3_optional: true,
    type: :uint32,
    json_name: "defaultAutoArchiveMinutes"

  field :default_thread_slowmode_ms, 16,
    proto3_optional: true,
    type: :uint32,
    json_name: "defaultThreadSlowmodeMs"

  field :content_warning, 17, proto3_optional: true, type: :bool, json_name: "contentWarning"

  field :content_warning_text, 18,
    proto3_optional: true,
    type: :string,
    json_name: "contentWarningText"

  field :voice_connection_limit, 19,
    proto3_optional: true,
    type: :uint32,
    json_name: "voiceConnectionLimit"

  field :forum, 20, type: Kitsulan.Guild.V1.ForumSettings
  field :url, 21, proto3_optional: true, type: :string
end

defmodule Kitsulan.Guild.V1.UpdateChannelResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateChannelResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Guild.V1.Channel
end

defmodule Kitsulan.Guild.V1.DeleteChannelRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteChannelRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Guild.V1.DeleteChannelResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteChannelResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.SetPermissionOverwriteRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetPermissionOverwriteRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :overwrite, 3, type: Kitsulan.Guild.V1.PermissionOverwrite
end

defmodule Kitsulan.Guild.V1.SetPermissionOverwriteResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetPermissionOverwriteResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Guild.V1.Channel
end

defmodule Kitsulan.Guild.V1.DeletePermissionOverwriteRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeletePermissionOverwriteRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :target, 3, type: Kitsulan.Guild.V1.OverwriteTarget, enum: true
  field :target_id, 4, type: :fixed64, json_name: "targetId"
end

defmodule Kitsulan.Guild.V1.DeletePermissionOverwriteResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeletePermissionOverwriteResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Guild.V1.Channel
end

defmodule Kitsulan.Guild.V1.ReplacePermissionOverwritesRequest do
  @moduledoc """
  Нужно право `manage_roles`. Изменить можно только переопределения с теми
  правами, что есть у самого; не тронутые запросом остаются как были.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.ReplacePermissionOverwritesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :overwrites, 3, repeated: true, type: Kitsulan.Guild.V1.PermissionOverwrite
end

defmodule Kitsulan.Guild.V1.ReplacePermissionOverwritesResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ReplacePermissionOverwritesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Guild.V1.Channel
end

defmodule Kitsulan.Guild.V1.ChannelPlacement do
  @moduledoc """
  Перемещение канала: в `parent_id` (0 — корень) сразу после `after_id`
  (0 — первым). Каналы, которых в запросе нет, — в том числе невидимые
  пользователю — сохраняют порядок между собой.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.ChannelPlacement",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :parent_id, 2, type: :fixed64, json_name: "parentId"
  field :after_id, 3, type: :fixed64, json_name: "afterId"
end

defmodule Kitsulan.Guild.V1.ReorderChannelsRequest do
  @moduledoc """
  Нужно право `manage_channels`. Перемещения применяются по порядку.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.ReorderChannelsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :placements, 2, repeated: true, type: Kitsulan.Guild.V1.ChannelPlacement
end

defmodule Kitsulan.Guild.V1.ReorderChannelsResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ReorderChannelsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channels, 1, repeated: true, type: Kitsulan.Guild.V1.Channel
end

defmodule Kitsulan.Guild.V1.CreateRoleRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateRoleRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :name, 2, type: :string
  field :permissions, 3, type: :fixed64
  field :color, 4, type: :fixed32
end

defmodule Kitsulan.Guild.V1.CreateRoleResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateRoleResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :role, 1, type: Kitsulan.Guild.V1.Role
end

defmodule Kitsulan.Guild.V1.UpdateRoleRequest do
  @moduledoc """
  Незаданное поле не меняется.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateRoleRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :role_id, 2, type: :fixed64, json_name: "roleId"
  field :name, 3, proto3_optional: true, type: :string
  field :permissions, 4, proto3_optional: true, type: :fixed64
  field :color, 5, proto3_optional: true, type: :fixed32
  field :position, 6, proto3_optional: true, type: :uint32
  field :hoist, 7, proto3_optional: true, type: :bool
  field :mentionable, 8, proto3_optional: true, type: :bool
  field :icon_blake3, 9, proto3_optional: true, type: :bytes, json_name: "iconBlake3"
  field :unicode_emoji, 10, proto3_optional: true, type: :string, json_name: "unicodeEmoji"
  field :hoist_position, 11, proto3_optional: true, type: :uint32, json_name: "hoistPosition"
end

defmodule Kitsulan.Guild.V1.UpdateRoleResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateRoleResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :role, 1, type: Kitsulan.Guild.V1.Role
end

defmodule Kitsulan.Guild.V1.DeleteRoleRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteRoleRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :role_id, 2, type: :fixed64, json_name: "roleId"
end

defmodule Kitsulan.Guild.V1.DeleteRoleResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteRoleResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.GetExpressionMetadataRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetExpressionMetadataRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :expression, 0

  field :emoji_id, 1, type: :fixed64, json_name: "emojiId", oneof: 0
  field :sticker_id, 2, type: :fixed64, json_name: "stickerId", oneof: 0
end

defmodule Kitsulan.Guild.V1.GetExpressionMetadataResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetExpressionMetadataResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :name, 3, type: :string
  field :animated, 4, type: :bool
  field :allow_cloning, 5, type: :bool, json_name: "allowCloning"
end

defmodule Kitsulan.Guild.V1.GetExpressionSourceRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetExpressionSourceRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :expression, 0

  field :emoji_id, 1, type: :fixed64, json_name: "emojiId", oneof: 0
  field :sticker_id, 2, type: :fixed64, json_name: "stickerId", oneof: 0
end

defmodule Kitsulan.Guild.V1.GetExpressionSourceResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetExpressionSourceResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
end

defmodule Kitsulan.Guild.V1.CloneGuildEmojiRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CloneGuildEmojiRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :source_emoji_id, 2, type: :fixed64, json_name: "sourceEmojiId"
end

defmodule Kitsulan.Guild.V1.CloneGuildEmojiResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CloneGuildEmojiResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :emoji, 1, type: Kitsulan.Guild.V1.GuildEmoji
end

defmodule Kitsulan.Guild.V1.CloneGuildStickerRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CloneGuildStickerRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :source_sticker_id, 2, type: :fixed64, json_name: "sourceStickerId"
end

defmodule Kitsulan.Guild.V1.CloneGuildStickerResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CloneGuildStickerResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sticker, 1, type: Kitsulan.Guild.V1.GuildSticker
end

defmodule Kitsulan.Guild.V1.ListGuildEmojisRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListGuildEmojisRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.ListGuildEmojisResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListGuildEmojisResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :emojis, 1, repeated: true, type: Kitsulan.Guild.V1.GuildEmoji
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Guild.V1.CreateGuildEmojisRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateGuildEmojisRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :emojis, 2, repeated: true, type: Kitsulan.Guild.V1.NewGuildEmoji
end

defmodule Kitsulan.Guild.V1.NewGuildEmoji do
  use Protobuf,
    full_name: "kitsulan.guild.v1.NewGuildEmoji",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :name, 1, type: :string
  field :blake3, 2, type: :bytes
end

defmodule Kitsulan.Guild.V1.CreateGuildEmojisResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateGuildEmojisResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :created, 1, repeated: true, type: Kitsulan.Guild.V1.GuildEmoji
  field :failed, 2, repeated: true, type: Kitsulan.Guild.V1.GuildEmojiFailure
end

defmodule Kitsulan.Guild.V1.GuildEmojiFailure do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GuildEmojiFailure",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :name, 1, type: :string
  field :error, 2, type: Kitsulan.Common.V1.Error
end

defmodule Kitsulan.Guild.V1.UpdateGuildEmojiRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateGuildEmojiRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :emoji_id, 2, type: :fixed64, json_name: "emojiId"
  field :name, 3, type: :string
end

defmodule Kitsulan.Guild.V1.UpdateGuildEmojiResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateGuildEmojiResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :emoji, 1, type: Kitsulan.Guild.V1.GuildEmoji
end

defmodule Kitsulan.Guild.V1.DeleteGuildEmojiRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteGuildEmojiRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :emoji_id, 2, type: :fixed64, json_name: "emojiId"
end

defmodule Kitsulan.Guild.V1.DeleteGuildEmojiResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteGuildEmojiResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.ListGuildStickersRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListGuildStickersRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.ListGuildStickersResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListGuildStickersResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :stickers, 1, repeated: true, type: Kitsulan.Guild.V1.GuildSticker
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Guild.V1.CreateGuildStickerRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateGuildStickerRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :name, 2, type: :string
  field :description, 3, type: :string
  field :tags, 4, repeated: true, type: :string
  field :blake3, 5, type: :bytes
end

defmodule Kitsulan.Guild.V1.CreateGuildStickerResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateGuildStickerResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sticker, 1, type: Kitsulan.Guild.V1.GuildSticker
end

defmodule Kitsulan.Guild.V1.UpdateGuildStickerRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateGuildStickerRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :sticker_id, 2, type: :fixed64, json_name: "stickerId"
  field :name, 3, proto3_optional: true, type: :string
  field :description, 4, proto3_optional: true, type: :string
  field :replace_tags, 5, type: :bool, json_name: "replaceTags"
  field :tags, 6, repeated: true, type: :string
end

defmodule Kitsulan.Guild.V1.UpdateGuildStickerResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateGuildStickerResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sticker, 1, type: Kitsulan.Guild.V1.GuildSticker
end

defmodule Kitsulan.Guild.V1.DeleteGuildStickerRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteGuildStickerRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :sticker_id, 2, type: :fixed64, json_name: "stickerId"
end

defmodule Kitsulan.Guild.V1.DeleteGuildStickerResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteGuildStickerResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.RoleHoistPosition do
  use Protobuf,
    full_name: "kitsulan.guild.v1.RoleHoistPosition",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :role_id, 1, type: :fixed64, json_name: "roleId"
  field :hoist_position, 2, type: :uint32, json_name: "hoistPosition"
end

defmodule Kitsulan.Guild.V1.SetRoleHoistPositionsRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetRoleHoistPositionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :positions, 2, repeated: true, type: Kitsulan.Guild.V1.RoleHoistPosition
end

defmodule Kitsulan.Guild.V1.SetRoleHoistPositionsResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetRoleHoistPositionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :roles, 1, repeated: true, type: Kitsulan.Guild.V1.Role
end

defmodule Kitsulan.Guild.V1.ResetRoleHoistPositionsRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ResetRoleHoistPositionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.ResetRoleHoistPositionsResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ResetRoleHoistPositionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :roles, 1, repeated: true, type: Kitsulan.Guild.V1.Role
end

defmodule Kitsulan.Guild.V1.ReorderRolesRequest do
  @moduledoc """
  Нужно право `manage_roles`. `role_ids` — новый порядок перечисленных ролей
  снизу вверх; они занимают те же места, что занимали. Неперечисленные (выше
  своих ролей, @everyone) остаются на местах. Переместить можно только роли
  ниже своей высшей.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.ReorderRolesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :role_ids, 2, repeated: true, type: :fixed64, json_name: "roleIds"
end

defmodule Kitsulan.Guild.V1.ReorderRolesResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ReorderRolesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :roles, 1, repeated: true, type: Kitsulan.Guild.V1.Role
end

defmodule Kitsulan.Guild.V1.UpdateMemberRequest do
  @moduledoc """
  Незаданное поле не меняется; `role_ids` заменяются целиком, если
  `replace_roles` выставлен.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateMemberRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
  field :nickname, 3, proto3_optional: true, type: :string
  field :replace_roles, 4, type: :bool, json_name: "replaceRoles"
  field :role_ids, 5, repeated: true, type: :fixed64, json_name: "roleIds"
  field :voice_mute, 6, proto3_optional: true, type: :bool, json_name: "voiceMute"
  field :voice_deaf, 7, proto3_optional: true, type: :bool, json_name: "voiceDeaf"
  field :timeout_until_ms, 8, proto3_optional: true, type: :int64, json_name: "timeoutUntilMs"
  field :timeout_reason, 9, type: :string, json_name: "timeoutReason"
  field :profile, 10, type: Kitsulan.Guild.V1.MemberProfilePatch
  field :mention_flags, 11, proto3_optional: true, type: :uint32, json_name: "mentionFlags"
end

defmodule Kitsulan.Guild.V1.MemberProfilePatch do
  @moduledoc """
  Только для собственного участия. Пропущенные поля не изменяются.
  Пустая строка и -1 у цвета возвращают наследование основного профиля.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.MemberProfilePatch",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :bio, 1, proto3_optional: true, type: :string
  field :pronouns, 2, proto3_optional: true, type: :string
  field :accent_color, 3, proto3_optional: true, type: :int32, json_name: "accentColor"
  field :avatar_blake3, 4, proto3_optional: true, type: :bytes, json_name: "avatarBlake3"
  field :banner_blake3, 5, proto3_optional: true, type: :bytes, json_name: "bannerBlake3"
  field :profile_flags, 6, proto3_optional: true, type: :uint32, json_name: "profileFlags"
end

defmodule Kitsulan.Guild.V1.UpdateMemberResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UpdateMemberResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :member, 1, type: Kitsulan.Guild.V1.Member
end

defmodule Kitsulan.Guild.V1.MoveVoiceMemberRequest do
  @moduledoc """
  Участник не в голосе — NOT_FOUND. Перенос — в голосовой канал этого
  сообщества, где у переносящего есть `connect` и `move_members`; права входа
  переносимого и пределы канала не проверяются, как в Discord. `move_members`
  нужно там, где подключение сейчас.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.MoveVoiceMemberRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
  field :channel_id, 3, type: :fixed64, json_name: "channelId"
  field :connection_id, 4, type: :fixed64, json_name: "connectionId"
end

defmodule Kitsulan.Guild.V1.MoveVoiceMemberResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.MoveVoiceMemberResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.KickMemberRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.KickMemberRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
  field :reason, 3, type: :string
end

defmodule Kitsulan.Guild.V1.KickMemberResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.KickMemberResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.Ban do
  use Protobuf,
    full_name: "kitsulan.guild.v1.Ban",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :reason, 2, type: :string
  field :banned_by_id, 3, type: :fixed64, json_name: "bannedById"
  field :banned_at_ms, 4, type: :int64, json_name: "bannedAtMs"
  field :expires_at_ms, 5, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Guild.V1.BanMemberRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.BanMemberRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
  field :reason, 3, type: :string
  field :duration_s, 4, type: :uint32, json_name: "durationS"
  field :delete_message_s, 5, type: :uint32, json_name: "deleteMessageS"
end

defmodule Kitsulan.Guild.V1.BanMemberResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.BanMemberResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.UnbanMemberRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UnbanMemberRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Guild.V1.UnbanMemberResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.UnbanMemberResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.ListBansRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListBansRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.MemberJoinInfo do
  @moduledoc """
  Снимок на момент вступления. Кода и автора может уже не быть в списке приглашений.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.MemberJoinInfo",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :source, 2, type: Kitsulan.Guild.V1.MemberJoinSource, enum: true
  field :invite_code, 3, type: :string, json_name: "inviteCode"
  field :inviter_id, 4, type: :fixed64, json_name: "inviterId"
end

defmodule Kitsulan.Guild.V1.SearchMembersRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SearchMembersRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :query, 2, type: :string
  field :role_ids, 3, repeated: true, type: :fixed64, json_name: "roleIds"
  field :sort, 4, type: Kitsulan.Guild.V1.MemberSort, enum: true
  field :descending, 5, type: :bool
  field :offset, 6, type: :uint32
  field :limit, 7, type: :uint32
  field :joined_since_ms, 8, type: :uint64, json_name: "joinedSinceMs"
  field :joined_until_ms, 9, type: :uint64, json_name: "joinedUntilMs"
  field :created_since_ms, 10, type: :uint64, json_name: "createdSinceMs"
  field :created_until_ms, 11, type: :uint64, json_name: "createdUntilMs"

  field :join_sources, 12,
    repeated: true,
    type: Kitsulan.Guild.V1.MemberJoinSource,
    json_name: "joinSources",
    enum: true

  field :invite_codes, 13, repeated: true, type: :string, json_name: "inviteCodes"
end

defmodule Kitsulan.Guild.V1.SearchMembersResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SearchMembersResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :members, 1, repeated: true, type: Kitsulan.Guild.V1.Member
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
  field :total, 3, type: :uint32

  field :join_info, 4,
    repeated: true,
    type: Kitsulan.Guild.V1.MemberJoinInfo,
    json_name: "joinInfo"
end

defmodule Kitsulan.Guild.V1.ListBansResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListBansResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :bans, 1, repeated: true, type: Kitsulan.Guild.V1.Ban
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Guild.V1.SetInviteVisitRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetInviteVisitRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :code, 2, type: :string
  field :allow_visit, 3, type: :bool, json_name: "allowVisit"
end

defmodule Kitsulan.Guild.V1.SetInviteVisitResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetInviteVisitResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.StartVisitRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.StartVisitRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Guild.V1.StartVisitResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.StartVisitResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :member, 2, type: :bool
  field :started_at_ms, 3, type: :int64, json_name: "startedAtMs"
  field :channel_id, 4, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Guild.V1.EndVisitRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.EndVisitRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.EndVisitResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.EndVisitResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.JoinVisitRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.JoinVisitRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.JoinVisitResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.JoinVisitResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.CreateInviteRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateInviteRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :expires_in_s, 3, type: :uint32, json_name: "expiresInS"
  field :max_uses, 4, type: :uint32, json_name: "maxUses"
  field :temporary, 5, type: :bool
end

defmodule Kitsulan.Guild.V1.CreateInviteResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateInviteResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :invite, 1, type: Kitsulan.Guild.V1.Invite
end

defmodule Kitsulan.Guild.V1.GetInviteRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetInviteRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Guild.V1.GetInviteResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetInviteResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :invite, 1, type: Kitsulan.Guild.V1.Invite
  field :preview, 2, type: Kitsulan.Guild.V1.GuildPreview
  field :inviter, 3, type: Kitsulan.Identity.V1.User

  field :public_images, 4,
    repeated: true,
    type: Kitsulan.Common.V1.PublicImage,
    json_name: "publicImages"
end

defmodule Kitsulan.Guild.V1.ListInvitesRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListInvitesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Guild.V1.ListInvitesResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListInvitesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :invites, 1, repeated: true, type: Kitsulan.Guild.V1.Invite
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Guild.V1.RevokeInviteRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.RevokeInviteRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Guild.V1.RevokeInviteResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.RevokeInviteResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.GetVanityCodeRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetVanityCodeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.GetVanityCodeResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.GetVanityCodeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :uses, 2, type: :uint32
end

defmodule Kitsulan.Guild.V1.SetVanityCodeRequest do
  @moduledoc """
  Код без учёта регистра и пробелов по краям.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.SetVanityCodeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :code, 2, type: :string
end

defmodule Kitsulan.Guild.V1.SetVanityCodeResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.SetVanityCodeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Guild.V1.JoinByInviteRequest do
  @moduledoc """
  Временный инвайт без подключённой сессии —
  `ERROR_REASON_TEMPORARY_INVITE_REQUIRES_PRESENCE` (паритет 2.2).
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.JoinByInviteRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Guild.V1.JoinByInviteResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.JoinByInviteResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.LeaveGuildRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.LeaveGuildRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :issued_at_ms, 2, type: :int64, json_name: "issuedAtMs"
  field :delete_my_messages, 3, type: :bool, json_name: "deleteMyMessages"
end

defmodule Kitsulan.Guild.V1.LeaveGuildResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.LeaveGuildResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :applied, 1, type: :bool
end

defmodule Kitsulan.Guild.V1.IncomingWebhook do
  @moduledoc """
  Р408. Секрет приходит только при создании и замене.
  """

  use Protobuf,
    full_name: "kitsulan.guild.v1.IncomingWebhook",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :webhook_id, 1, type: :fixed64, json_name: "webhookId"
  field :name, 2, type: :string
  field :channel_id, 3, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Guild.V1.ListIncomingWebhooksRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListIncomingWebhooksRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Guild.V1.ListIncomingWebhooksResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.ListIncomingWebhooksResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :webhooks, 1, repeated: true, type: Kitsulan.Guild.V1.IncomingWebhook
end

defmodule Kitsulan.Guild.V1.CreateIncomingWebhookRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateIncomingWebhookRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :name, 2, type: :string
end

defmodule Kitsulan.Guild.V1.CreateIncomingWebhookResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.CreateIncomingWebhookResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :webhook, 1, type: Kitsulan.Guild.V1.IncomingWebhook
  field :token, 2, type: :string
end

defmodule Kitsulan.Guild.V1.RenameIncomingWebhookRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.RenameIncomingWebhookRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :webhook_id, 2, type: :fixed64, json_name: "webhookId"
  field :name, 3, type: :string
end

defmodule Kitsulan.Guild.V1.RenameIncomingWebhookResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.RenameIncomingWebhookResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Guild.V1.RotateIncomingWebhookRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.RotateIncomingWebhookRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :webhook_id, 2, type: :fixed64, json_name: "webhookId"
end

defmodule Kitsulan.Guild.V1.RotateIncomingWebhookResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.RotateIncomingWebhookResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :token, 1, type: :string
end

defmodule Kitsulan.Guild.V1.DeleteIncomingWebhookRequest do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteIncomingWebhookRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :webhook_id, 2, type: :fixed64, json_name: "webhookId"
end

defmodule Kitsulan.Guild.V1.DeleteIncomingWebhookResponse do
  use Protobuf,
    full_name: "kitsulan.guild.v1.DeleteIncomingWebhookResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end
