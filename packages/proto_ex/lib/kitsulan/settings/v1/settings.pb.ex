defmodule Kitsulan.Settings.V1.NotificationLevel do
  @moduledoc """
  Что уведомлять.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.settings.v1.NotificationLevel",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :NOTIFICATION_LEVEL_UNSPECIFIED, 0
  field :NOTIFICATION_LEVEL_ALL, 1
  field :NOTIFICATION_LEVEL_MENTIONS, 2
  field :NOTIFICATION_LEVEL_NONE, 3
end

defmodule Kitsulan.Settings.V1.DmMediaFilter do
  @moduledoc """
  Отображение чувствительных медиа в личных сообщениях.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.settings.v1.DmMediaFilter",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :DM_MEDIA_FILTER_UNSPECIFIED, 0
  field :DM_MEDIA_FILTER_SHOW, 1
  field :DM_MEDIA_FILTER_BLUR, 2
  field :DM_MEDIA_FILTER_BLOCK, 3
end

defmodule Kitsulan.Settings.V1.NsfwDisplay do
  @moduledoc """
  Как показывать каналы NSFW (Р41).
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.settings.v1.NsfwDisplay",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :NSFW_DISPLAY_UNSPECIFIED, 0
  field :NSFW_DISPLAY_SHOW, 1
  field :NSFW_DISPLAY_WARN, 2
  field :NSFW_DISPLAY_HIDE, 3
end

defmodule Kitsulan.Settings.V1.StatusChoice do
  @moduledoc """
  Статус, который человек выбрал сам. Это выбор, а не присутствие: в сети
  ли он, решают его подключённые устройства (`gateway.v1.Presence`).
  `Sync` без статуса появляется с выбранным здесь.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.settings.v1.StatusChoice",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :STATUS_CHOICE_UNSPECIFIED, 0
  field :STATUS_CHOICE_ONLINE, 1
  field :STATUS_CHOICE_IDLE, 2
  field :STATUS_CHOICE_DO_NOT_DISTURB, 3
  field :STATUS_CHOICE_INVISIBLE, 4
end

defmodule Kitsulan.Settings.V1.TimeFormat do
  @moduledoc """
  Часы: 12 или 24.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.settings.v1.TimeFormat",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :TIME_FORMAT_UNSPECIFIED, 0
  field :TIME_FORMAT_TWELVE_HOUR, 1
  field :TIME_FORMAT_TWENTY_FOUR_HOUR, 2
end

defmodule Kitsulan.Settings.V1.TimestampFormat do
  @moduledoc """
  Как писать даты.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.settings.v1.TimestampFormat",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :TIMESTAMP_FORMAT_UNSPECIFIED, 0
  field :TIMESTAMP_FORMAT_ISO_8601, 1
  field :TIMESTAMP_FORMAT_DAY_MONTH_YEAR, 2
  field :TIMESTAMP_FORMAT_MONTH_DAY_YEAR, 3
end

defmodule Kitsulan.Settings.V1.StickerAnimation do
  @moduledoc """
  Когда двигать стикеры.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.settings.v1.StickerAnimation",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :STICKER_ANIMATION_UNSPECIFIED, 0
  field :STICKER_ANIMATION_ALWAYS, 1
  field :STICKER_ANIMATION_ON_INTERACTION, 2
  field :STICKER_ANIMATION_NEVER, 3
end

defmodule Kitsulan.Settings.V1.SpoilerReveal do
  @moduledoc """
  Когда открывать спойлеры.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.settings.v1.SpoilerReveal",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :SPOILER_REVEAL_UNSPECIFIED, 0
  field :SPOILER_REVEAL_ALWAYS, 1
  field :SPOILER_REVEAL_ON_CLICK, 2
  field :SPOILER_REVEAL_IF_MODERATOR, 3
end

defmodule Kitsulan.Settings.V1.NotificationSettings do
  @moduledoc """
  Уведомления гильдии или одного её канала. Нет настройки — всё по
  умолчанию: уровень наследуется, ничего не заглушено и не отключено.
  """

  use Protobuf,
    full_name: "kitsulan.settings.v1.NotificationSettings",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :level, 3, type: Kitsulan.Settings.V1.NotificationLevel, enum: true
  field :muted, 4, type: :bool
  field :muted_until_ms, 5, type: :int64, json_name: "mutedUntilMs"
  field :updated_at_ms, 6, type: :int64, json_name: "updatedAtMs"
  field :suppress_everyone, 7, type: :bool, json_name: "suppressEveryone"
  field :suppress_roles, 8, type: :bool, json_name: "suppressRoles"
  field :hide_unread_badge, 9, type: :bool, json_name: "hideUnreadBadge"
  field :hide_muted_channels, 11, type: :bool, json_name: "hideMutedChannels"
  field :collapsed, 10, type: :bool

  field :unread_badges, 12,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.NotificationLevel,
    json_name: "unreadBadges",
    enum: true

  field :hide_new_posts, 13, proto3_optional: true, type: :bool, json_name: "hideNewPosts"
end

defmodule Kitsulan.Settings.V1.GuildFolder do
  @moduledoc """
  Папка гильдий в боковой панели.
  """

  use Protobuf,
    full_name: "kitsulan.settings.v1.GuildFolder",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :folder_id, 1, type: :sint32, json_name: "folderId"
  field :name, 2, type: :string
  field :color, 3, proto3_optional: true, type: :fixed32
  field :icon, 4, type: :string
  field :icon_when_collapsed, 5, type: :bool, json_name: "iconWhenCollapsed"
  field :guild_ids, 6, repeated: true, type: :fixed64, json_name: "guildIds"
end

defmodule Kitsulan.Settings.V1.GuildFolderList do
  @moduledoc """
  Список — сообщением: у сообщения есть «не задано», у repeated — нет.
  """

  use Protobuf,
    full_name: "kitsulan.settings.v1.GuildFolderList",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :folders, 1, repeated: true, type: Kitsulan.Settings.V1.GuildFolder
end

defmodule Kitsulan.Settings.V1.DomainList do
  use Protobuf,
    full_name: "kitsulan.settings.v1.DomainList",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :domains, 1, repeated: true, type: :string
end

defmodule Kitsulan.Settings.V1.CustomStatus do
  @moduledoc """
  Статус-текст (Р293): строка рядом со статусом. Видят все, кому виден статус
  человека (`gateway.v1.Presence.custom_status`); у невидимки — никто, кроме
  него самого.
  """

  use Protobuf,
    full_name: "kitsulan.settings.v1.CustomStatus",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :text, 1, type: :string
  field :emoji, 2, type: :string
  field :expires_at_ms, 3, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Settings.V1.UserSettings do
  @moduledoc """
  Настройки аккаунта — у аккаунта, а не у устройства (Р46). Приходят в
  `Synced`, изменение — всем устройствам событием `UserSettingsUpdated`.

  Незаданное поле — умолчание клиента: ядро умолчаний не знает. Из этих
  настроек ядро само читает `status` и `custom_status`. Строки — до 64 байт.
  """

  use Protobuf,
    full_name: "kitsulan.settings.v1.UserSettings",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :nsfw_display, 1,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.NsfwDisplay,
    json_name: "nsfwDisplay",
    enum: true

  field :updated_at_ms, 2, type: :int64, json_name: "updatedAtMs"
  field :status, 3, proto3_optional: true, type: Kitsulan.Settings.V1.StatusChoice, enum: true

  field :status_resets_at_ms, 4,
    proto3_optional: true,
    type: :int64,
    json_name: "statusResetsAtMs"

  field :status_resets_to, 5,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.StatusChoice,
    json_name: "statusResetsTo",
    enum: true

  field :locale, 6, proto3_optional: true, type: :string
  field :regional_format, 7, proto3_optional: true, type: :string, json_name: "regionalFormat"

  field :time_format, 8,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.TimeFormat,
    json_name: "timeFormat",
    enum: true

  field :timestamp_format, 9,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.TimestampFormat,
    json_name: "timestampFormat",
    enum: true

  field :theme, 10, proto3_optional: true, type: :string
  field :developer_mode, 11, proto3_optional: true, type: :bool, json_name: "developerMode"

  field :message_display_compact, 12,
    proto3_optional: true,
    type: :bool,
    json_name: "messageDisplayCompact"

  field :inline_attachment_media, 13,
    proto3_optional: true,
    type: :bool,
    json_name: "inlineAttachmentMedia"

  field :inline_embed_media, 14, proto3_optional: true, type: :bool, json_name: "inlineEmbedMedia"
  field :render_embeds, 15, proto3_optional: true, type: :bool, json_name: "renderEmbeds"
  field :render_reactions, 16, proto3_optional: true, type: :bool, json_name: "renderReactions"

  field :render_spoilers, 17,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.SpoilerReveal,
    json_name: "renderSpoilers",
    enum: true

  field :gif_auto_play, 18, proto3_optional: true, type: :bool, json_name: "gifAutoPlay"
  field :animate_emoji, 19, proto3_optional: true, type: :bool, json_name: "animateEmoji"

  field :animate_stickers, 20,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.StickerAnimation,
    json_name: "animateStickers",
    enum: true

  field :default_hide_muted_channels, 21,
    proto3_optional: true,
    type: :bool,
    json_name: "defaultHideMutedChannels"

  field :afk_timeout_ms, 22, proto3_optional: true, type: :uint32, json_name: "afkTimeoutMs"
  field :guild_folders, 23, type: Kitsulan.Settings.V1.GuildFolderList, json_name: "guildFolders"
  field :trusted_domains, 24, type: Kitsulan.Settings.V1.DomainList, json_name: "trustedDomains"

  field :client_preferences, 25,
    proto3_optional: true,
    type: :bytes,
    json_name: "clientPreferences"

  field :client_preferences_version, 26, type: :uint64, json_name: "clientPreferencesVersion"
  field :home_seen_version, 27, proto3_optional: true, type: :uint64, json_name: "homeSeenVersion"

  field :home_welcome_dismissed, 28,
    proto3_optional: true,
    type: :bool,
    json_name: "homeWelcomeDismissed"

  field :custom_status, 29, type: Kitsulan.Settings.V1.CustomStatus, json_name: "customStatus"

  field :friend_source_flags, 30,
    proto3_optional: true,
    type: :uint32,
    json_name: "friendSourceFlags"

  field :default_guilds_restricted, 31,
    proto3_optional: true,
    type: :bool,
    json_name: "defaultGuildsRestricted"

  field :restricted_guilds, 32,
    type: Kitsulan.Settings.V1.RestrictedGuilds,
    json_name: "restrictedGuilds"

  field :friend_dm_filter, 33,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.DmMediaFilter,
    json_name: "friendDmFilter",
    enum: true

  field :non_friend_dm_filter, 34,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.DmMediaFilter,
    json_name: "nonFriendDmFilter",
    enum: true

  field :incoming_call_flags, 35,
    proto3_optional: true,
    type: :uint32,
    json_name: "incomingCallFlags"

  field :group_dm_add_permission_flags, 36,
    proto3_optional: true,
    type: :uint32,
    json_name: "groupDmAddPermissionFlags"

  field :profile_privacy, 37, proto3_optional: true, type: :uint32, json_name: "profilePrivacy"

  field :default_share_voice_activity, 38,
    proto3_optional: true,
    type: :bool,
    json_name: "defaultShareVoiceActivity"

  field :bot_default_guilds_restricted, 39,
    proto3_optional: true,
    type: :bool,
    json_name: "botDefaultGuildsRestricted"

  field :bot_restricted_guilds, 40,
    type: Kitsulan.Settings.V1.RestrictedGuilds,
    json_name: "botRestrictedGuilds"
end

defmodule Kitsulan.Settings.V1.RestrictedGuilds do
  use Protobuf,
    full_name: "kitsulan.settings.v1.RestrictedGuilds",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_ids, 1, repeated: true, type: :fixed64, json_name: "guildIds"
end

defmodule Kitsulan.Settings.V1.SetUserSettingsRequest do
  @moduledoc """
  Незаданное поле не меняется; поля — как в `UserSettings`.

  Каждое поле применяется по своему времени: если `issued_at_ms` не старше
  последнего изменения этого поля (docs/contracts/transport.md § 1.3).
  `client_preferences` — не по времени: версия, на которой они построены,
  должна совпасть с текущей. Не совпала — ERROR_CODE_CONFLICT, из запроса
  не применено ничего, а текущие настройки едут в `details` ошибки
  (`kitsulan.settings.v1.UserSettings`): клиент сливает свои изменения с
  ними и повторяет.
  """

  use Protobuf,
    full_name: "kitsulan.settings.v1.SetUserSettingsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :nsfw_display, 1,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.NsfwDisplay,
    json_name: "nsfwDisplay",
    enum: true

  field :issued_at_ms, 2, type: :int64, json_name: "issuedAtMs"
  field :status, 3, proto3_optional: true, type: Kitsulan.Settings.V1.StatusChoice, enum: true

  field :status_resets_at_ms, 4,
    proto3_optional: true,
    type: :int64,
    json_name: "statusResetsAtMs"

  field :status_resets_to, 5,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.StatusChoice,
    json_name: "statusResetsTo",
    enum: true

  field :locale, 6, proto3_optional: true, type: :string
  field :regional_format, 7, proto3_optional: true, type: :string, json_name: "regionalFormat"

  field :time_format, 8,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.TimeFormat,
    json_name: "timeFormat",
    enum: true

  field :timestamp_format, 9,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.TimestampFormat,
    json_name: "timestampFormat",
    enum: true

  field :theme, 10, proto3_optional: true, type: :string
  field :developer_mode, 11, proto3_optional: true, type: :bool, json_name: "developerMode"

  field :message_display_compact, 12,
    proto3_optional: true,
    type: :bool,
    json_name: "messageDisplayCompact"

  field :inline_attachment_media, 13,
    proto3_optional: true,
    type: :bool,
    json_name: "inlineAttachmentMedia"

  field :inline_embed_media, 14, proto3_optional: true, type: :bool, json_name: "inlineEmbedMedia"
  field :render_embeds, 15, proto3_optional: true, type: :bool, json_name: "renderEmbeds"
  field :render_reactions, 16, proto3_optional: true, type: :bool, json_name: "renderReactions"

  field :render_spoilers, 17,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.SpoilerReveal,
    json_name: "renderSpoilers",
    enum: true

  field :gif_auto_play, 18, proto3_optional: true, type: :bool, json_name: "gifAutoPlay"
  field :animate_emoji, 19, proto3_optional: true, type: :bool, json_name: "animateEmoji"

  field :animate_stickers, 20,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.StickerAnimation,
    json_name: "animateStickers",
    enum: true

  field :default_hide_muted_channels, 21,
    proto3_optional: true,
    type: :bool,
    json_name: "defaultHideMutedChannels"

  field :afk_timeout_ms, 22, proto3_optional: true, type: :uint32, json_name: "afkTimeoutMs"
  field :guild_folders, 23, type: Kitsulan.Settings.V1.GuildFolderList, json_name: "guildFolders"
  field :trusted_domains, 24, type: Kitsulan.Settings.V1.DomainList, json_name: "trustedDomains"

  field :client_preferences, 25,
    proto3_optional: true,
    type: :bytes,
    json_name: "clientPreferences"

  field :client_preferences_version, 26, type: :uint64, json_name: "clientPreferencesVersion"
  field :custom_status, 29, type: Kitsulan.Settings.V1.CustomStatus, json_name: "customStatus"

  field :friend_source_flags, 30,
    proto3_optional: true,
    type: :uint32,
    json_name: "friendSourceFlags"

  field :default_guilds_restricted, 31,
    proto3_optional: true,
    type: :bool,
    json_name: "defaultGuildsRestricted"

  field :restricted_guilds, 32,
    type: Kitsulan.Settings.V1.RestrictedGuilds,
    json_name: "restrictedGuilds"

  field :friend_dm_filter, 33,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.DmMediaFilter,
    json_name: "friendDmFilter",
    enum: true

  field :non_friend_dm_filter, 34,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.DmMediaFilter,
    json_name: "nonFriendDmFilter",
    enum: true

  field :incoming_call_flags, 35,
    proto3_optional: true,
    type: :uint32,
    json_name: "incomingCallFlags"

  field :group_dm_add_permission_flags, 36,
    proto3_optional: true,
    type: :uint32,
    json_name: "groupDmAddPermissionFlags"

  field :profile_privacy, 37, proto3_optional: true, type: :uint32, json_name: "profilePrivacy"

  field :default_share_voice_activity, 38,
    proto3_optional: true,
    type: :bool,
    json_name: "defaultShareVoiceActivity"

  field :bot_default_guilds_restricted, 39,
    proto3_optional: true,
    type: :bool,
    json_name: "botDefaultGuildsRestricted"

  field :bot_restricted_guilds, 40,
    type: Kitsulan.Settings.V1.RestrictedGuilds,
    json_name: "botRestrictedGuilds"
end

defmodule Kitsulan.Settings.V1.SetUserSettingsResponse do
  use Protobuf,
    full_name: "kitsulan.settings.v1.SetUserSettingsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :settings, 1, type: Kitsulan.Settings.V1.UserSettings
  field :applied, 2, type: :bool
end

defmodule Kitsulan.Settings.V1.SetNotificationSettingsRequest do
  use Protobuf,
    full_name: "kitsulan.settings.v1.SetNotificationSettingsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :level, 3, type: Kitsulan.Settings.V1.NotificationLevel, enum: true
  field :muted, 4, type: :bool
  field :muted_until_ms, 5, type: :int64, json_name: "mutedUntilMs"
  field :issued_at_ms, 6, type: :int64, json_name: "issuedAtMs"
  field :suppress_everyone, 7, type: :bool, json_name: "suppressEveryone"
  field :suppress_roles, 8, type: :bool, json_name: "suppressRoles"
  field :hide_unread_badge, 9, type: :bool, json_name: "hideUnreadBadge"
  field :hide_muted_channels, 11, type: :bool, json_name: "hideMutedChannels"
  field :collapsed, 10, type: :bool

  field :unread_badges, 12,
    proto3_optional: true,
    type: Kitsulan.Settings.V1.NotificationLevel,
    json_name: "unreadBadges",
    enum: true

  field :hide_new_posts, 13, proto3_optional: true, type: :bool, json_name: "hideNewPosts"
end

defmodule Kitsulan.Settings.V1.SetNotificationSettingsResponse do
  use Protobuf,
    full_name: "kitsulan.settings.v1.SetNotificationSettingsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :settings, 1, type: Kitsulan.Settings.V1.NotificationSettings
  field :applied, 2, type: :bool
end
