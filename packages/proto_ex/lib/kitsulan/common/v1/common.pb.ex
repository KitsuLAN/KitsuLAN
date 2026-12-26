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

defmodule Kitsulan.Common.V1.FieldReason do
  @moduledoc """
  Почему поле запроса не годится: общие правила полей.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.common.v1.FieldReason",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :FIELD_REASON_UNSPECIFIED, 0
  field :FIELD_REASON_REQUIRED, 1
  field :FIELD_REASON_TOO_SHORT, 2
  field :FIELD_REASON_TOO_LONG, 3
  field :FIELD_REASON_OUT_OF_RANGE, 4
  field :FIELD_REASON_TOO_MANY, 5
  field :FIELD_REASON_BAD_FORMAT, 6
  field :FIELD_REASON_UNKNOWN_VALUE, 7
  field :FIELD_REASON_DUPLICATE, 8
  field :FIELD_REASON_TAKEN, 9
  field :FIELD_REASON_NOT_FOUND, 10
  field :FIELD_REASON_WRONG, 11
  field :FIELD_REASON_NOT_ALLOWED, 12
end

defmodule Kitsulan.Common.V1.ErrorReason do
  @moduledoc """
  Почему — точнее, чем `ErrorCode`: по причине клиент строит свой текст на
  языке интерфейса и решает, что показать. Причины сгруппированы по коду, с
  которым приходят; параметры (`Error.params`) — у каждой. Новые причины
  добавляются, старые не меняют смысла; незнакомую клиент понимает по коду.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.common.v1.ErrorReason",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ERROR_REASON_UNSPECIFIED, 0
  field :ERROR_REASON_SESSION_REQUIRED, 1
  field :ERROR_REASON_SESSION_INVALID, 2
  field :ERROR_REASON_WRONG_CREDENTIALS, 3
  field :ERROR_REASON_WRONG_RECOVERY_CODE, 4
  field :ERROR_REASON_WRONG_CODE, 5
  field :ERROR_REASON_WRONG_PASSWORD, 6
  field :ERROR_REASON_PASSKEY_REFUSED, 7
  field :ERROR_REASON_LOGIN_TICKET_STALE, 8
  field :ERROR_REASON_CHALLENGE_EXPIRED, 9
  field :ERROR_REASON_ACCOUNT_DEACTIVATED, 10
  field :ERROR_REASON_ATTACHMENTS_DISABLED, 20
  field :ERROR_REASON_PUBLIC_FILES_DISABLED, 21
  field :ERROR_REASON_PASSKEYS_UNAVAILABLE, 22
  field :ERROR_REASON_NO_PASSKEYS, 23
  field :ERROR_REASON_OWNS_GUILDS, 24
  field :ERROR_REASON_LAST_ADMIN, 25
  field :ERROR_REASON_ADMIN_TOTP_REQUIRED, 26
  field :ERROR_REASON_NODE_COPY_GONE, 27
  field :ERROR_REASON_RELEASE_MESSAGE_LOCKED, 28
  field :ERROR_REASON_EXTERNAL_LINKS_DISABLED, 29
  field :ERROR_REASON_CHANNEL_FOLLOWS_OTHERS, 30
  field :ERROR_REASON_THREAD_ARCHIVED, 31
  field :ERROR_REASON_THREAD_LOCKED, 32
  field :ERROR_REASON_CHANNEL_HAS_THREADS, 33
  field :ERROR_REASON_TEMPORARY_INVITE_REQUIRES_PRESENCE, 34
  field :ERROR_REASON_MESSAGE_TOO_LONG, 40
  field :ERROR_REASON_FILE_TOO_LARGE, 41
  field :ERROR_REASON_GUILD_LIMIT, 42
  field :ERROR_REASON_CHANNEL_LIMIT, 43
  field :ERROR_REASON_ROLE_LIMIT, 44
  field :ERROR_REASON_REACTION_LIMIT, 45
  field :ERROR_REASON_PIN_LIMIT, 46
  field :ERROR_REASON_EMOJI_LIMIT, 47
  field :ERROR_REASON_STICKER_LIMIT, 48
  field :ERROR_REASON_FILE_QUOTA, 49
  field :ERROR_REASON_SETTINGS_TOO_LARGE, 50
  field :ERROR_REASON_SHORT_LINK_LIMIT, 51
  field :ERROR_REASON_FOLLOW_LIMIT, 52
  field :ERROR_REASON_THREAD_LIMIT, 53
  field :ERROR_REASON_THREAD_MEMBER_LIMIT, 54
  field :ERROR_REASON_TOO_FREQUENT, 60
  field :ERROR_REASON_TOO_MANY_ATTEMPTS, 61
  field :ERROR_REASON_LOGIN_PAUSED, 62
  field :ERROR_REASON_SLOWMODE, 63
  field :ERROR_REASON_PUBLISH_RATE, 64
  field :ERROR_REASON_REQUEST_IN_PROGRESS, 70
  field :ERROR_REASON_VERSION_CHANGED, 71
  field :ERROR_REASON_REPORT_FLOW_OUTDATED, 72
  field :ERROR_REASON_USERNAME_TAKEN, 80
  field :ERROR_REASON_PASSKEY_EXISTS, 81
  field :ERROR_REASON_TOTP_ENABLED, 82
  field :ERROR_REASON_ALREADY_FOLLOWING, 83
  field :ERROR_REASON_THREAD_EXISTS, 84
  field :ERROR_REASON_REPORT_EXISTS, 85
  field :ERROR_REASON_STORAGE_UNAVAILABLE, 90
  field :ERROR_REASON_DISK_LOW, 91
  field :ERROR_REASON_TIMED_OUT, 100
  field :ERROR_REASON_ACCOUNT_TOO_NEW, 101
  field :ERROR_REASON_MEMBERSHIP_TOO_NEW, 102
  field :ERROR_REASON_FOLLOW_TARGET_NOT_ADULT, 103
  field :ERROR_REASON_FOLLOW_TARGET_NEEDS_WARNING, 104
  field :ERROR_REASON_MEMBER_DMS_DISABLED, 105
  field :ERROR_REASON_VANITY_CODE_TAKEN, 106
  field :ERROR_REASON_SECOND_FACTOR_REQUIRED, 107
  field :ERROR_REASON_VOICE_CONNECTION_REPLACED, 108
  field :ERROR_REASON_BOOKMARK_LIMIT, 109
  field :ERROR_REASON_SENSITIVE_MEDIA_BLOCKED, 110
  field :ERROR_REASON_ENTRANCE_SOUND_LIMIT, 111
  field :ERROR_REASON_SHARED_THEME_LIMIT, 112
  field :ERROR_REASON_SAVED_MEDIA_LIMIT, 113
  field :ERROR_REASON_APPLICATION_LIMIT, 114
  field :ERROR_REASON_DIRECTORY_APPLICATIONS_PAUSED, 115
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

defmodule Kitsulan.Common.V1.FieldViolation.ParamsEntry do
  use Protobuf,
    full_name: "kitsulan.common.v1.FieldViolation.ParamsEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: :string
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
  field :reason, 3, type: Kitsulan.Common.V1.FieldReason, enum: true
  field :params, 4, repeated: true, type: Kitsulan.Common.V1.FieldViolation.ParamsEntry, map: true
end

defmodule Kitsulan.Common.V1.Error.ParamsEntry do
  use Protobuf,
    full_name: "kitsulan.common.v1.Error.ParamsEntry",
    map: true,
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :key, 1, type: :string
  field :value, 2, type: :string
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
  field :reason, 7, type: Kitsulan.Common.V1.ErrorReason, enum: true
  field :params, 8, repeated: true, type: Kitsulan.Common.V1.Error.ParamsEntry, map: true
  field :request_id, 9, type: :string, json_name: "requestId"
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
  field :mldsa44_public_key, 7, type: :bytes, json_name: "mldsa44PublicKey"
  field :key_binding, 8, type: :bytes, json_name: "keyBinding"
end

defmodule Kitsulan.Common.V1.PublicImage do
  @moduledoc """
  Картинка, которую можно показать без входа (Р289, Р291): адрес с ключом
  узла Kitsunebi гостя на чтение `kitsulan:instance` (Р366; узел без ключей —
  с паспортом на чтение ровно этого файла); `expires_at_ms` — срок ключа.
  """

  use Protobuf,
    full_name: "kitsulan.common.v1.PublicImage",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blake3, 1, type: :bytes
  field :url, 2, type: :string
  field :expires_at_ms, 3, type: :int64, json_name: "expiresAtMs"
end
