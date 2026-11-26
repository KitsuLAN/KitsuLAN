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
end

defmodule Kitsulan.Settings.V1.UserSettings do
  @moduledoc """
  Настройки аккаунта — у аккаунта, а не у устройства (Р46). Изменение
  приходит всем устройствам событием `UserSettingsUpdated`.
  """

  use Protobuf,
    full_name: "kitsulan.settings.v1.UserSettings",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :nsfw_display, 1,
    type: Kitsulan.Settings.V1.NsfwDisplay,
    json_name: "nsfwDisplay",
    enum: true

  field :updated_at_ms, 2, type: :int64, json_name: "updatedAtMs"
end

defmodule Kitsulan.Settings.V1.SetUserSettingsRequest do
  use Protobuf,
    full_name: "kitsulan.settings.v1.SetUserSettingsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :nsfw_display, 1,
    type: Kitsulan.Settings.V1.NsfwDisplay,
    json_name: "nsfwDisplay",
    enum: true

  field :issued_at_ms, 2, type: :int64, json_name: "issuedAtMs"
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
end

defmodule Kitsulan.Settings.V1.SetNotificationSettingsResponse do
  use Protobuf,
    full_name: "kitsulan.settings.v1.SetNotificationSettingsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :settings, 1, type: Kitsulan.Settings.V1.NotificationSettings
  field :applied, 2, type: :bool
end
