defmodule Kitsulan.Common.V1.ErrorCode do
  @moduledoc """
  Код ошибки команды или шлюза.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.common.v1.ErrorCode",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ERROR_CODE_UNSPECIFIED, 0
  field :ERROR_CODE_INVALID_ARGUMENT, 1
  field :ERROR_CODE_UNAUTHENTICATED, 2
  field :ERROR_CODE_PERMISSION_DENIED, 3
  field :ERROR_CODE_NOT_FOUND, 4
  field :ERROR_CODE_ALREADY_EXISTS, 5
  field :ERROR_CODE_CONFLICT, 6
  field :ERROR_CODE_RATE_LIMITED, 7
  field :ERROR_CODE_LIMIT_EXCEEDED, 8
  field :ERROR_CODE_UNAVAILABLE, 9
  field :ERROR_CODE_INTERNAL, 10
  field :ERROR_CODE_FAILED_PRECONDITION, 11
end

defmodule Kitsulan.Common.V1.RateLimitScope do
  @moduledoc """
  Что именно ограничено по частоте: клиент блокирует только это.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.common.v1.RateLimitScope",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :RATE_LIMIT_SCOPE_UNSPECIFIED, 0
  field :RATE_LIMIT_SCOPE_COMMAND, 1
  field :RATE_LIMIT_SCOPE_CHANNEL, 2
  field :RATE_LIMIT_SCOPE_CLIENT, 3
end

defmodule Kitsulan.Common.V1.ClientKind do
  @moduledoc """
  Вид клиента.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.common.v1.ClientKind",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :CLIENT_KIND_UNSPECIFIED, 0
  field :CLIENT_KIND_DESKTOP, 1
  field :CLIENT_KIND_WEB, 2
  field :CLIENT_KIND_MOBILE, 3
  field :CLIENT_KIND_BOT, 4
end

defmodule Kitsulan.Common.V1.FieldViolation do
  @moduledoc """
  Нарушение правила конкретного поля запроса.
  """

  use Protobuf,
    full_name: "kitsulan.common.v1.FieldViolation",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :field, 1, type: :string
  field :description, 2, type: :string
end

defmodule Kitsulan.Common.V1.Error do
  @moduledoc """
  Подробности ошибки команды. Едет в конверте ошибки Connect элементом
  `details` с типом `kitsulan.common.v1.Error` (docs/contracts/transport.md).
  """

  use Protobuf,
    full_name: "kitsulan.common.v1.Error",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: Kitsulan.Common.V1.ErrorCode, enum: true
  field :message, 2, type: :string

  field :field_violations, 3,
    repeated: true,
    type: Kitsulan.Common.V1.FieldViolation,
    json_name: "fieldViolations"

  field :retry_after_ms, 4, type: :uint32, json_name: "retryAfterMs"

  field :rate_limit_scope, 5,
    type: Kitsulan.Common.V1.RateLimitScope,
    json_name: "rateLimitScope",
    enum: true

  field :rate_limit_scope_id, 6, type: :fixed64, json_name: "rateLimitScopeId"
end

defmodule Kitsulan.Common.V1.ClientInfo do
  @moduledoc """
  Что клиент сообщает о себе при входе и подключении к шлюзу.
  """

  use Protobuf,
    full_name: "kitsulan.common.v1.ClientInfo",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :kind, 1, type: Kitsulan.Common.V1.ClientKind, enum: true
  field :version, 2, type: :string
end

defmodule Kitsulan.Common.V1.InstanceInfo do
  @moduledoc """
  Инстанс KitsuLAN глазами клиента.
  """

  use Protobuf,
    full_name: "kitsulan.common.v1.InstanceInfo",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :public_key, 1, type: :bytes, json_name: "publicKey"
  field :name, 2, type: :string
  field :description, 3, type: :string
  field :icon_blake3, 4, type: :bytes, json_name: "iconBlake3"
  field :background_blake3, 5, type: :bytes, json_name: "backgroundBlake3"
  field :passkeys, 6, type: :bool
end

defmodule Kitsulan.Common.V1.PublicImage do
  @moduledoc """
  Картинка, которую можно показать без входа (Р289, Р291): адрес с паспортом
  на чтение ровно этого файла.
  """

  use Protobuf,
    full_name: "kitsulan.common.v1.PublicImage",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blake3, 1, type: :bytes
  field :url, 2, type: :string
  field :expires_at_ms, 3, type: :int64, json_name: "expiresAtMs"
end
