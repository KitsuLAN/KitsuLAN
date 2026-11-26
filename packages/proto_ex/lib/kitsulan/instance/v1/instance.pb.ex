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
end
