defmodule Kitsulan.Instance.V1.RegistrationMode do
  @moduledoc """
  Кто может зарегистрироваться.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.instance.v1.RegistrationMode",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :REGISTRATION_MODE_UNSPECIFIED, 0
  field :REGISTRATION_MODE_OPEN, 1
  field :REGISTRATION_MODE_INVITE_ONLY, 2
  field :REGISTRATION_MODE_CLOSED, 3
end

defmodule Kitsulan.Instance.V1.PlacementBuiltin do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.instance.v1.PlacementBuiltin",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :PLACEMENT_BUILTIN_UNSPECIFIED, 0
  field :PLACEMENT_BUILTIN_DEFAULT, 1
  field :PLACEMENT_BUILTIN_INSTANCE_ADMIN, 2
end

defmodule Kitsulan.Instance.V1.PlacementKeep do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.instance.v1.PlacementKeep",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :PLACEMENT_KEEP_UNSPECIFIED, 0
  field :PLACEMENT_KEEP_DAYS, 1
  field :PLACEMENT_KEEP_FOREVER, 2
  field :PLACEMENT_KEEP_UNTIL_SWARM_HEALTHY, 3
end

defmodule Kitsulan.Instance.V1.InstanceLimits do
  @moduledoc """
  Пределы инстанса, которые клиент проверяет до отправки.
  """

  use Protobuf,
    full_name: "kitsulan.instance.v1.InstanceLimits",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :max_message_length, 1, type: :uint32, json_name: "maxMessageLength"
  field :max_attachment_bytes, 2, type: :uint64, json_name: "maxAttachmentBytes"
  field :max_attachments_per_message, 3, type: :uint32, json_name: "maxAttachmentsPerMessage"
  field :max_guilds_per_user, 4, type: :uint32, json_name: "maxGuildsPerUser"
  field :presence_full_guild_limit, 5, type: :uint32, json_name: "presenceFullGuildLimit"
  field :large_attachment_bytes, 6, type: :uint64, json_name: "largeAttachmentBytes"
  field :max_voice_bitrate, 7, type: :uint32, json_name: "maxVoiceBitrate"
  field :max_profile_image_bytes, 8, type: :uint64, json_name: "maxProfileImageBytes"
  field :max_screen_share_height, 9, type: :uint32, json_name: "maxScreenShareHeight"
  field :max_screen_share_fps, 10, type: :uint32, json_name: "maxScreenShareFps"
  field :max_screen_share_bitrate, 11, type: :uint32, json_name: "maxScreenShareBitrate"
  field :max_camera_height, 12, type: :uint32, json_name: "maxCameraHeight"
  field :max_bookmarks, 13, type: :uint32, json_name: "maxBookmarks"
  field :max_saved_media, 14, type: :uint32, json_name: "maxSavedMedia"
  field :max_group_dm_members, 15, type: :uint32, json_name: "maxGroupDmMembers"
end

defmodule Kitsulan.Instance.V1.InstanceUser do
  @moduledoc """
  Человек глазами администратора сервера.
  """

  use Protobuf,
    full_name: "kitsulan.instance.v1.InstanceUser",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :admin, 2, type: :bool
  field :deactivated_at_ms, 3, type: :int64, json_name: "deactivatedAtMs"
  field :created_at_ms, 4, type: :int64, json_name: "createdAtMs"
  field :last_seen_at_ms, 5, type: :int64, json_name: "lastSeenAtMs"
  field :devices, 6, type: :uint32
  field :totp_enabled, 7, type: :bool, json_name: "totpEnabled"
end

defmodule Kitsulan.Instance.V1.ListUsersRequest do
  use Protobuf,
    full_name: "kitsulan.instance.v1.ListUsersRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :query, 1, type: :string
  field :limit, 2, type: :uint32
  field :after_user_id, 3, type: :fixed64, json_name: "afterUserId"
end

defmodule Kitsulan.Instance.V1.ListUsersResponse do
  use Protobuf,
    full_name: "kitsulan.instance.v1.ListUsersResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :users, 1, repeated: true, type: Kitsulan.Instance.V1.InstanceUser
end

defmodule Kitsulan.Instance.V1.DeactivateUserRequest do
  use Protobuf,
    full_name: "kitsulan.instance.v1.DeactivateUserRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :reason, 2, type: :string
end

defmodule Kitsulan.Instance.V1.DeactivateUserResponse do
  use Protobuf,
    full_name: "kitsulan.instance.v1.DeactivateUserResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Instance.V1.InstanceUser
end

defmodule Kitsulan.Instance.V1.ReactivateUserRequest do
  use Protobuf,
    full_name: "kitsulan.instance.v1.ReactivateUserRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :reason, 2, type: :string
end

defmodule Kitsulan.Instance.V1.ReactivateUserResponse do
  use Protobuf,
    full_name: "kitsulan.instance.v1.ReactivateUserResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Instance.V1.InstanceUser
end

defmodule Kitsulan.Instance.V1.PlacementRule do
  @moduledoc """
  Правило размещения большого файла (Р219): где и сколько его держать.
  Срабатывает одно, самое точное (Р246): администратор сервера → канал → роль
  в сообществе (самая высокая из ролей отправителя) → сообщество → по
  умолчанию; на одном уровне правило с условием размера важнее.
  """

  use Protobuf,
    full_name: "kitsulan.instance.v1.PlacementRule",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :rule_id, 1, type: :fixed64, json_name: "ruleId"
  field :title, 2, type: :string
  field :builtin, 3, type: Kitsulan.Instance.V1.PlacementBuiltin, enum: true
  field :guild_id, 4, type: :fixed64, json_name: "guildId"
  field :role_id, 5, type: :fixed64, json_name: "roleId"
  field :channel_id, 6, type: :fixed64, json_name: "channelId"
  field :size_above_bytes, 7, type: :uint64, json_name: "sizeAboveBytes"
  field :keep, 8, type: Kitsulan.Instance.V1.PlacementKeep, enum: true
  field :keep_days, 9, type: :uint32, json_name: "keepDays"
  field :healthy_people, 10, type: :uint32, json_name: "healthyPeople"
  field :outside_quota, 11, type: :bool, json_name: "outsideQuota"
end

defmodule Kitsulan.Instance.V1.GetPlacementRulesRequest do
  use Protobuf,
    full_name: "kitsulan.instance.v1.GetPlacementRulesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Instance.V1.GetPlacementRulesResponse do
  use Protobuf,
    full_name: "kitsulan.instance.v1.GetPlacementRulesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :rules, 1, repeated: true, type: Kitsulan.Instance.V1.PlacementRule
  field :version, 2, type: :uint64
end

defmodule Kitsulan.Instance.V1.SavePlacementRulesRequest do
  use Protobuf,
    full_name: "kitsulan.instance.v1.SavePlacementRulesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :rules, 1, repeated: true, type: Kitsulan.Instance.V1.PlacementRule
  field :expected_version, 2, type: :uint64, json_name: "expectedVersion"
end

defmodule Kitsulan.Instance.V1.SavePlacementRulesResponse do
  use Protobuf,
    full_name: "kitsulan.instance.v1.SavePlacementRulesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :rules, 1, repeated: true, type: Kitsulan.Instance.V1.PlacementRule
  field :version, 2, type: :uint64
end

defmodule Kitsulan.Instance.V1.GetInstanceInfoRequest do
  use Protobuf,
    full_name: "kitsulan.instance.v1.GetInstanceInfoRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Instance.V1.GetInstanceInfoResponse do
  use Protobuf,
    full_name: "kitsulan.instance.v1.GetInstanceInfoResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :instance, 1, type: Kitsulan.Common.V1.InstanceInfo
  field :registration, 2, type: Kitsulan.Instance.V1.RegistrationMode, enum: true

  field :login_providers, 3,
    repeated: true,
    type: Kitsulan.Identity.V1.LinkedProvider,
    json_name: "loginProviders",
    enum: true

  field :limits, 4, type: Kitsulan.Instance.V1.InstanceLimits
  field :min_protocol_version, 5, type: :uint32, json_name: "minProtocolVersion"
  field :max_protocol_version, 6, type: :uint32, json_name: "maxProtocolVersion"
  field :server_time_ms, 7, type: :int64, json_name: "serverTimeMs"
  field :setup_required, 8, type: :bool, json_name: "setupRequired"
  field :static_url, 9, type: :string, json_name: "staticUrl"
  field :files_url, 10, type: :string, json_name: "filesUrl"
  field :voice, 11, type: :bool

  field :public_images, 12,
    repeated: true,
    type: Kitsulan.Common.V1.PublicImage,
    json_name: "publicImages"

  field :public_files, 13, type: :bool, json_name: "publicFiles"
  field :external_short_links, 14, type: :bool, json_name: "externalShortLinks"

  field :voice_nodes, 15,
    repeated: true,
    type: Kitsulan.Instance.V1.VoiceNode,
    json_name: "voiceNodes"

  field :connection_providers, 16,
    repeated: true,
    type: Kitsulan.Instance.V1.ConnectionProvider,
    json_name: "connectionProviders"

  field :email_enabled, 17, type: :bool, json_name: "emailEnabled"
  field :privacy_profile, 18, type: :string, json_name: "privacyProfile"
end

defmodule Kitsulan.Instance.V1.ConnectionProvider do
  use Protobuf,
    full_name: "kitsulan.instance.v1.ConnectionProvider",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :string
  field :name, 2, type: :string
  field :login_enabled, 3, type: :bool, json_name: "loginEnabled"
end

defmodule Kitsulan.Instance.V1.VoiceNode do
  @moduledoc """
  Голосовой узел (Р341): LiveKit, на котором идут звонки. Звонок целиком живёт
  на одном узле, пока в нём кто-то есть.
  """

  use Protobuf,
    full_name: "kitsulan.instance.v1.VoiceNode",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :node_id, 1, type: :fixed64, json_name: "nodeId"
  field :name, 2, type: :string
  field :emoji, 3, type: :string
  field :probe_url, 4, type: :string, json_name: "probeUrl"
  field :e2ee_only, 5, type: :bool, json_name: "e2eeOnly"
end

defmodule Kitsulan.Instance.V1.SetupInstanceRequest do
  use Protobuf,
    full_name: "kitsulan.instance.v1.SetupInstanceRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :setup_code, 1, type: :string, json_name: "setupCode"
  field :instance_name, 2, type: :string, json_name: "instanceName"
  field :registration, 3, type: Kitsulan.Instance.V1.RegistrationMode, enum: true
  field :admin_username, 4, type: :string, json_name: "adminUsername"
  field :admin_password, 5, type: :string, json_name: "adminPassword"
  field :admin_display_name, 6, type: :string, json_name: "adminDisplayName"
  field :device_name, 7, type: :string, json_name: "deviceName"
  field :client, 8, type: Kitsulan.Common.V1.ClientInfo
end

defmodule Kitsulan.Instance.V1.SetupInstanceResponse do
  use Protobuf,
    full_name: "kitsulan.instance.v1.SetupInstanceResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :instance, 1, type: Kitsulan.Common.V1.InstanceInfo
  field :registration, 2, type: Kitsulan.Instance.V1.RegistrationMode, enum: true
  field :admin, 3, type: Kitsulan.Identity.V1.User
  field :session, 4, type: Kitsulan.Identity.V1.Session
  field :recovery_codes, 5, repeated: true, type: :string, json_name: "recoveryCodes"
end

defmodule Kitsulan.Instance.V1.CreateInstanceInviteRequest do
  use Protobuf,
    full_name: "kitsulan.instance.v1.CreateInstanceInviteRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :expires_in_s, 1, type: :uint32, json_name: "expiresInS"
  field :max_uses, 2, type: :uint32, json_name: "maxUses"
end

defmodule Kitsulan.Instance.V1.CreateInstanceInviteResponse do
  use Protobuf,
    full_name: "kitsulan.instance.v1.CreateInstanceInviteResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :expires_at_ms, 2, type: :int64, json_name: "expiresAtMs"
  field :max_uses, 3, type: :uint32, json_name: "maxUses"
end

defmodule Kitsulan.Instance.V1.UpdateInstanceSettingsRequest do
  use Protobuf,
    full_name: "kitsulan.instance.v1.UpdateInstanceSettingsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :instance_name, 1, proto3_optional: true, type: :string, json_name: "instanceName"

  field :registration, 2,
    proto3_optional: true,
    type: Kitsulan.Instance.V1.RegistrationMode,
    enum: true

  field :change_log_days, 3, proto3_optional: true, type: :uint32, json_name: "changeLogDays"
  field :description, 4, proto3_optional: true, type: :string
  field :icon_blake3, 5, proto3_optional: true, type: :bytes, json_name: "iconBlake3"
  field :background_blake3, 6, proto3_optional: true, type: :bytes, json_name: "backgroundBlake3"
  field :max_bookmarks, 7, proto3_optional: true, type: :uint32, json_name: "maxBookmarks"
  field :max_saved_media, 8, proto3_optional: true, type: :uint32, json_name: "maxSavedMedia"
end

defmodule Kitsulan.Instance.V1.UpdateInstanceSettingsResponse do
  use Protobuf,
    full_name: "kitsulan.instance.v1.UpdateInstanceSettingsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :instance, 1, type: Kitsulan.Common.V1.InstanceInfo
  field :registration, 2, type: Kitsulan.Instance.V1.RegistrationMode, enum: true
  field :change_log_days, 3, type: :uint32, json_name: "changeLogDays"
  field :max_bookmarks, 4, type: :uint32, json_name: "maxBookmarks"
  field :max_saved_media, 5, type: :uint32, json_name: "maxSavedMedia"
end
