defmodule Kitsulan.Identity.V1.UserFlag do
  @moduledoc """
  Флаги пользователя: номера битов в `User.flags`.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.identity.v1.UserFlag",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :USER_FLAG_UNSPECIFIED, 0
  field :USER_FLAG_BOT, 1
  field :USER_FLAG_INSTANCE_ADMIN, 2
  field :USER_FLAG_DELETED, 3
end

defmodule Kitsulan.Identity.V1.CredentialKind do
  @moduledoc """
  Вид способа входа.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.identity.v1.CredentialKind",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :CREDENTIAL_KIND_UNSPECIFIED, 0
  field :CREDENTIAL_KIND_PASSWORD, 1
  field :CREDENTIAL_KIND_PASSKEY, 2
  field :CREDENTIAL_KIND_EMAIL, 3
  field :CREDENTIAL_KIND_PHONE, 4
  field :CREDENTIAL_KIND_TOTP, 5
end

defmodule Kitsulan.Identity.V1.LinkedProvider do
  @moduledoc """
  Внешний провайдер привязки.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.identity.v1.LinkedProvider",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :LINKED_PROVIDER_UNSPECIFIED, 0
  field :LINKED_PROVIDER_STEAM, 1
  field :LINKED_PROVIDER_MINECRAFT, 2
  field :LINKED_PROVIDER_BATTLE_NET, 3
  field :LINKED_PROVIDER_OIDC, 4
  field :LINKED_PROVIDER_DOMAIN, 5
  field :LINKED_PROVIDER_BLUESKY, 6
end

defmodule Kitsulan.Identity.V1.LinkedVisibility do
  @moduledoc """
  Кому видна привязка: номера битов в `LinkedAccount.visibility`.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.identity.v1.LinkedVisibility",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :LINKED_VISIBILITY_UNSPECIFIED, 0
  field :LINKED_VISIBILITY_EVERYONE, 1
  field :LINKED_VISIBILITY_FRIENDS, 2
  field :LINKED_VISIBILITY_MUTUAL_GUILDS, 3
end

defmodule Kitsulan.Identity.V1.BotAction do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.identity.v1.BotAction",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :BOT_ACTION_UNSPECIFIED, 0
  field :BOT_ACTION_CREATE, 1
  field :BOT_ACTION_ROTATE, 2
  field :BOT_ACTION_REVOKE, 3
  field :BOT_ACTION_REQUEST_LIVE, 4
  field :BOT_ACTION_REQUEST_PERMISSIONS, 5
end

defmodule Kitsulan.Identity.V1.ProfileImageKind do
  @moduledoc """
  Картинки в `kitsulan:instance`: их видит любой человек инстанса.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.identity.v1.ProfileImageKind",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :PROFILE_IMAGE_KIND_UNSPECIFIED, 0
  field :PROFILE_IMAGE_KIND_AVATAR, 1
  field :PROFILE_IMAGE_KIND_BANNER, 2
  field :PROFILE_IMAGE_KIND_GUILD_ICON, 3
  field :PROFILE_IMAGE_KIND_GUILD_BANNER, 4
  field :PROFILE_IMAGE_KIND_GUILD_SPLASH, 5
  field :PROFILE_IMAGE_KIND_GUILD_EMBED_SPLASH, 6
  field :PROFILE_IMAGE_KIND_INSTANCE_ICON, 7
  field :PROFILE_IMAGE_KIND_INSTANCE_BACKGROUND, 8
  field :PROFILE_IMAGE_KIND_GUILD_EMOJI, 9
  field :PROFILE_IMAGE_KIND_GUILD_STICKER, 10
  field :PROFILE_IMAGE_KIND_GUILD_ROLE_ICON, 11
end

defmodule Kitsulan.Identity.V1.NotificationPreview do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.identity.v1.NotificationPreview",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :NOTIFICATION_PREVIEW_UNSPECIFIED, 0
  field :NOTIFICATION_PREVIEW_HIDDEN, 1
  field :NOTIFICATION_PREVIEW_SENDER, 2
  field :NOTIFICATION_PREVIEW_TEXT, 3
end

defmodule Kitsulan.Identity.V1.LoginHandoffStatus do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.identity.v1.LoginHandoffStatus",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :LOGIN_HANDOFF_STATUS_UNSPECIFIED, 0
  field :LOGIN_HANDOFF_STATUS_PENDING, 1
  field :LOGIN_HANDOFF_STATUS_APPROVED, 2
  field :LOGIN_HANDOFF_STATUS_DENIED, 3
  field :LOGIN_HANDOFF_STATUS_EXPIRED, 4
end

defmodule Kitsulan.Identity.V1.PasskeyRelayStatus do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.identity.v1.PasskeyRelayStatus",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :PASSKEY_RELAY_STATUS_UNSPECIFIED, 0
  field :PASSKEY_RELAY_STATUS_PENDING, 1
  field :PASSKEY_RELAY_STATUS_DONE, 2
  field :PASSKEY_RELAY_STATUS_EXPIRED, 3
end

defmodule Kitsulan.Identity.V1.User do
  @moduledoc """
  Пользователь глазами других: в гильдиях, упоминаниях, списках.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.User",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :username, 2, type: :string
  field :display_name, 3, type: :string, json_name: "displayName"
  field :avatar_blake3, 4, type: :bytes, json_name: "avatarBlake3"
  field :flags, 5, type: :fixed32
  field :home, 6, type: Kitsulan.Identity.V1.UserHome
  field :banner_blake3, 7, type: :bytes, json_name: "bannerBlake3"
  field :mention_flags, 8, type: :uint32, json_name: "mentionFlags"
end

defmodule Kitsulan.Identity.V1.UserHome do
  @moduledoc """
  Дом человека из другого инстанса (Р98): глобальная ссылка — пара
  (ключ инстанса, id).
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.UserHome",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :instance_key, 1, type: :bytes, json_name: "instanceKey"
  field :user_id, 2, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Identity.V1.Session do
  @moduledoc """
  Сессия устройства.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.Session",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :token, 1, type: :string
  field :device_id, 2, type: :fixed64, json_name: "deviceId"
  field :expires_at_ms, 3, type: :int64, json_name: "expiresAtMs"
  field :reactivation_ticket, 4, type: :string, json_name: "reactivationTicket"
end

defmodule Kitsulan.Identity.V1.Credential do
  @moduledoc """
  Способ входа, без секретов.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.Credential",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :credential_id, 1, type: :fixed64, json_name: "credentialId"
  field :kind, 2, type: Kitsulan.Identity.V1.CredentialKind, enum: true
  field :label, 3, type: :string
  field :can_login, 4, type: :bool, json_name: "canLogin"
  field :can_recover, 5, type: :bool, json_name: "canRecover"
  field :last_used_at_ms, 6, type: :int64, json_name: "lastUsedAtMs"
  field :created_at_ms, 7, type: :int64, json_name: "createdAtMs"
end

defmodule Kitsulan.Identity.V1.LinkedAccount do
  @moduledoc """
  Привязанная внешняя учётная запись.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.LinkedAccount",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :linked_account_id, 1, type: :fixed64, json_name: "linkedAccountId"
  field :provider, 2, type: Kitsulan.Identity.V1.LinkedProvider, enum: true
  field :external_id, 3, type: :string, json_name: "externalId"
  field :name, 4, type: :string
  field :verified_at_ms, 5, type: :int64, json_name: "verifiedAtMs"
  field :visibility, 6, type: :fixed32
  field :can_login, 7, type: :bool, json_name: "canLogin"
  field :can_recover, 8, type: :bool, json_name: "canRecover"
end

defmodule Kitsulan.Identity.V1.Device do
  @moduledoc """
  Устройство, на котором открыта сессия.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.Device",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :device_id, 1, type: :fixed64, json_name: "deviceId"
  field :name, 2, type: :string
  field :kind, 3, type: Kitsulan.Common.V1.ClientKind, enum: true
  field :last_seen_at_ms, 4, type: :int64, json_name: "lastSeenAtMs"
  field :current, 5, type: :bool
end

defmodule Kitsulan.Identity.V1.Account do
  @moduledoc """
  Учётная запись глазами её владельца.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.Account",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :credentials, 2, repeated: true, type: Kitsulan.Identity.V1.Credential

  field :linked_accounts, 3,
    repeated: true,
    type: Kitsulan.Identity.V1.LinkedAccount,
    json_name: "linkedAccounts"

  field :recovery_codes_left, 4, type: :uint32, json_name: "recoveryCodesLeft"
  field :password_changed_at_ms, 5, type: :int64, json_name: "passwordChangedAtMs"
  field :totp_enabled, 6, type: :bool, json_name: "totpEnabled"
  field :about, 7, type: Kitsulan.Identity.V1.ProfileAbout
  field :passkey_mfa, 8, type: :bool, json_name: "passkeyMfa"
end

defmodule Kitsulan.Identity.V1.ApplicationBot do
  @moduledoc """
  Вход, восстановление, профиль и устройства. Команды — по HTTP
  (docs/contracts/transport.md).
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.ApplicationBot",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application_id, 1, type: :fixed64, json_name: "applicationId"
  field :bot_id, 2, type: :fixed64, json_name: "botId"
  field :name, 3, type: :string
  field :requests_send, 4, type: :bool, json_name: "requestsSend"
  field :requests_history, 5, type: :bool, json_name: "requestsHistory"
  field :requests_live, 6, type: :bool, json_name: "requestsLive"
  field :requests_thread_send, 7, type: :bool, json_name: "requestsThreadSend"
end

defmodule Kitsulan.Identity.V1.ManageApplicationBotRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ManageApplicationBotRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application_id, 1, type: :fixed64, json_name: "applicationId"
  field :action, 2, type: Kitsulan.Identity.V1.BotAction, enum: true
  field :request_send, 3, type: :bool, json_name: "requestSend"
  field :request_history, 4, type: :bool, json_name: "requestHistory"
  field :request_live, 5, type: :bool, json_name: "requestLive"
  field :request_thread_send, 6, type: :bool, json_name: "requestThreadSend"
end

defmodule Kitsulan.Identity.V1.ManageApplicationBotResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ManageApplicationBotResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :token, 1, type: :string
end

defmodule Kitsulan.Identity.V1.GuildBot do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GuildBot",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :bot, 1, type: Kitsulan.Identity.V1.ApplicationBot
  field :send, 2, type: :bool
  field :history, 3, type: :bool
  field :live, 4, type: :bool
  field :thread_send, 5, type: :bool, json_name: "threadSend"
  field :role_id, 6, type: :fixed64, json_name: "roleId"
end

defmodule Kitsulan.Identity.V1.ListGuildBotsRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListGuildBotsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Identity.V1.ListGuildBotsResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListGuildBotsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :installations, 1, repeated: true, type: Kitsulan.Identity.V1.GuildBot
end

defmodule Kitsulan.Identity.V1.PreviewGuildBotRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.PreviewGuildBotRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :application_id, 2, type: :fixed64, json_name: "applicationId"
end

defmodule Kitsulan.Identity.V1.PreviewGuildBotResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.PreviewGuildBotResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :bot, 1, type: Kitsulan.Identity.V1.ApplicationBot
end

defmodule Kitsulan.Identity.V1.InstallGuildBotRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.InstallGuildBotRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :application_id, 2, type: :fixed64, json_name: "applicationId"
  field :bot_id, 3, type: :fixed64, json_name: "botId"
  field :send, 4, type: :bool
  field :history, 5, type: :bool
  field :live, 6, type: :bool
  field :thread_send, 7, type: :bool, json_name: "threadSend"
  field :use_role, 8, type: :bool, json_name: "useRole"
end

defmodule Kitsulan.Identity.V1.InstallGuildBotResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.InstallGuildBotResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.RemoveGuildBotRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RemoveGuildBotRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :application_id, 2, type: :fixed64, json_name: "applicationId"
end

defmodule Kitsulan.Identity.V1.RemoveGuildBotResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RemoveGuildBotResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.DeveloperApplication do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DeveloperApplication",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application_id, 1, type: :fixed64, json_name: "applicationId"
  field :name, 2, type: :string
  field :bot, 3, type: Kitsulan.Identity.V1.ApplicationBot
  field :has_token, 4, type: :bool, json_name: "hasToken"
end

defmodule Kitsulan.Identity.V1.OauthClient do
  use Protobuf,
    full_name: "kitsulan.identity.v1.OauthClient",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application_id, 1, type: :uint64, json_name: "applicationId"
  field :redirect_uri, 2, type: :string, json_name: "redirectUri"
  field :confidential, 3, type: :bool
end

defmodule Kitsulan.Identity.V1.OauthGrant do
  use Protobuf,
    full_name: "kitsulan.identity.v1.OauthGrant",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application_id, 1, type: :uint64, json_name: "applicationId"
  field :name, 2, type: :string
  field :scope, 3, type: :string
  field :expires_at, 4, type: :int64, json_name: "expiresAt"
end

defmodule Kitsulan.Identity.V1.ListOauthApplicationsRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListOauthApplicationsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ListOauthApplicationsResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListOauthApplicationsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :clients, 1, repeated: true, type: Kitsulan.Identity.V1.OauthClient
  field :grants, 2, repeated: true, type: Kitsulan.Identity.V1.OauthGrant
end

defmodule Kitsulan.Identity.V1.ConfigureOauthClientRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ConfigureOauthClientRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :client, 1, type: Kitsulan.Identity.V1.OauthClient
  field :disable, 2, type: :bool
end

defmodule Kitsulan.Identity.V1.ConfigureOauthClientResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ConfigureOauthClientResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :client_secret, 1, type: :string, json_name: "clientSecret"
end

defmodule Kitsulan.Identity.V1.PreviewOauthConsentRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.PreviewOauthConsentRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :query, 1, type: :string
end

defmodule Kitsulan.Identity.V1.PreviewOauthConsentResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.PreviewOauthConsentResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :name, 1, type: :string
  field :redirect_uri, 2, type: :string, json_name: "redirectUri"
  field :scope, 3, type: :string
  field :username, 4, type: :string
  field :revision, 5, type: :string
  field :application_id, 6, type: :uint64, json_name: "applicationId"
end

defmodule Kitsulan.Identity.V1.DecideOauthConsentRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DecideOauthConsentRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :query, 1, type: :string
  field :revision, 2, type: :string
  field :approve, 3, type: :bool
  field :guilds, 4, type: :bool
end

defmodule Kitsulan.Identity.V1.DecideOauthConsentResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DecideOauthConsentResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :location, 1, type: :string
end

defmodule Kitsulan.Identity.V1.RevokeOauthGrantRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RevokeOauthGrantRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application_id, 1, type: :uint64, json_name: "applicationId"
end

defmodule Kitsulan.Identity.V1.RevokeOauthGrantResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RevokeOauthGrantResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ListDeveloperApplicationsRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListDeveloperApplicationsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ListDeveloperApplicationsResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListDeveloperApplicationsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :applications, 1, repeated: true, type: Kitsulan.Identity.V1.DeveloperApplication
  field :can_create, 2, type: :bool, json_name: "canCreate"
  field :limit, 3, type: :uint32
end

defmodule Kitsulan.Identity.V1.CreateDeveloperApplicationRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.CreateDeveloperApplicationRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :name, 1, type: :string
end

defmodule Kitsulan.Identity.V1.CreateDeveloperApplicationResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.CreateDeveloperApplicationResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application, 1, type: Kitsulan.Identity.V1.DeveloperApplication
end

defmodule Kitsulan.Identity.V1.RenameDeveloperApplicationRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RenameDeveloperApplicationRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application_id, 1, type: :fixed64, json_name: "applicationId"
  field :name, 2, type: :string
end

defmodule Kitsulan.Identity.V1.RenameDeveloperApplicationResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RenameDeveloperApplicationResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application, 1, type: Kitsulan.Identity.V1.DeveloperApplication
end

defmodule Kitsulan.Identity.V1.DeleteDeveloperApplicationRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DeleteDeveloperApplicationRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application_id, 1, type: :fixed64, json_name: "applicationId"
end

defmodule Kitsulan.Identity.V1.DeleteDeveloperApplicationResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DeleteDeveloperApplicationResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.RegisterRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RegisterRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :username, 1, type: :string
  field :password, 2, type: :string
  field :display_name, 3, type: :string, json_name: "displayName"
  field :device_name, 4, type: :string, json_name: "deviceName"
  field :client, 5, type: Kitsulan.Common.V1.ClientInfo
  field :instance_invite, 6, type: :string, json_name: "instanceInvite"
end

defmodule Kitsulan.Identity.V1.RegisterResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RegisterResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :session, 2, type: Kitsulan.Identity.V1.Session
  field :recovery_codes, 3, repeated: true, type: :string, json_name: "recoveryCodes"
end

defmodule Kitsulan.Identity.V1.GetEmailStatusRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetEmailStatusRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetEmailStatusResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetEmailStatusResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :linked, 1, type: :bool
  field :recovery, 2, type: :bool
  field :check_ip, 3, type: :bool, json_name: "checkIp"
end

defmodule Kitsulan.Identity.V1.BeginEmailChangeResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.BeginEmailChangeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.RequestEmailResetResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RequestEmailResetResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ResetEmailPasswordResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ResetEmailPasswordResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.BeginEmailChangeRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.BeginEmailChangeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :address, 1, type: :string
  field :password, 2, type: :string
end

defmodule Kitsulan.Identity.V1.UpdateEmailResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.UpdateEmailResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :linked, 1, type: :bool
  field :recovery, 2, type: :bool
  field :check_ip, 3, type: :bool, json_name: "checkIp"
end

defmodule Kitsulan.Identity.V1.UpdateEmailRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.UpdateEmailRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :password, 1, type: :string
  field :totp, 2, type: :string
  field :address, 3, type: :string
  field :code, 4, type: :string
  field :recovery, 5, type: :bool
  field :check_ip, 6, type: :bool, json_name: "checkIp"
  field :remove, 7, type: :bool
end

defmodule Kitsulan.Identity.V1.RequestEmailResetRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RequestEmailResetRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :address, 1, type: :string
end

defmodule Kitsulan.Identity.V1.ResetEmailPasswordRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ResetEmailPasswordRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :address, 1, type: :string
  field :code, 2, type: :string
  field :new_password, 3, type: :string, json_name: "newPassword"
  field :totp, 4, type: :string
end

defmodule Kitsulan.Identity.V1.LoginRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.LoginRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :username, 1, type: :string
  field :password, 2, type: :string
  field :device_name, 3, type: :string, json_name: "deviceName"
  field :client, 4, type: Kitsulan.Common.V1.ClientInfo
  field :email_code, 5, type: :string, json_name: "emailCode"
end

defmodule Kitsulan.Identity.V1.LoginResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.LoginResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :session, 2, type: Kitsulan.Identity.V1.Session

  field :second_factor, 3,
    type: Kitsulan.Identity.V1.SecondFactorChallenge,
    json_name: "secondFactor"

  field :email_code_required, 4, type: :bool, json_name: "emailCodeRequired"
end

defmodule Kitsulan.Identity.V1.SecondFactorChallenge do
  @moduledoc """
  Пароль верный, нужен второй шаг входа (Ш5.5а).
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.SecondFactorChallenge",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ticket, 1, type: :string
  field :expires_at_ms, 2, type: :int64, json_name: "expiresAtMs"
  field :totp, 3, type: :bool
  field :passkey, 4, type: :bool
end

defmodule Kitsulan.Identity.V1.LoginSecondFactorRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.LoginSecondFactorRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ticket, 1, type: :string
  field :code, 2, type: :string
  field :passkey, 3, type: Kitsulan.Identity.V1.PasskeyAssertion
end

defmodule Kitsulan.Identity.V1.LoginSecondFactorResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.LoginSecondFactorResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :session, 2, type: Kitsulan.Identity.V1.Session
end

defmodule Kitsulan.Identity.V1.RecoverWithCodeRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RecoverWithCodeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :username, 1, type: :string
  field :recovery_code, 2, type: :string, json_name: "recoveryCode"
  field :new_password, 3, proto3_optional: true, type: :string, json_name: "newPassword"
  field :device_name, 4, type: :string, json_name: "deviceName"
  field :client, 5, type: Kitsulan.Common.V1.ClientInfo
end

defmodule Kitsulan.Identity.V1.RecoverWithCodeResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RecoverWithCodeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :session, 2, type: Kitsulan.Identity.V1.Session
  field :recovery_codes_left, 3, type: :uint32, json_name: "recoveryCodesLeft"
end

defmodule Kitsulan.Identity.V1.LogoutRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.LogoutRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.LogoutResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.LogoutResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetAccountRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetAccountRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetAccountResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetAccountResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :account, 1, type: Kitsulan.Identity.V1.Account
end

defmodule Kitsulan.Identity.V1.RegenerateRecoveryCodesRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RegenerateRecoveryCodesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :confirmation, 0

  field :password, 1, type: :string, oneof: 0
  field :passkey, 2, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
end

defmodule Kitsulan.Identity.V1.RegenerateRecoveryCodesResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RegenerateRecoveryCodesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :recovery_codes, 1, repeated: true, type: :string, json_name: "recoveryCodes"
end

defmodule Kitsulan.Identity.V1.EnableTotpRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.EnableTotpRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :confirmation, 0

  field :secret, 1, type: :string
  field :code, 2, type: :string
  field :password, 3, type: :string, oneof: 0
  field :passkey, 4, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
end

defmodule Kitsulan.Identity.V1.EnableTotpResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.EnableTotpResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :backup_codes, 2, repeated: true, type: :string, json_name: "backupCodes"
end

defmodule Kitsulan.Identity.V1.SetPasskeySecondFactorRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetPasskeySecondFactorRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :confirmation, 0

  field :enabled, 1, type: :bool
  field :password, 2, type: :string, oneof: 0
  field :passkey, 3, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
end

defmodule Kitsulan.Identity.V1.SetPasskeySecondFactorResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetPasskeySecondFactorResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :backup_codes, 1, repeated: true, type: :string, json_name: "backupCodes"
end

defmodule Kitsulan.Identity.V1.RegenerateBackupCodesRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RegenerateBackupCodesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :confirmation, 0

  field :password, 1, type: :string, oneof: 0
  field :passkey, 2, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
end

defmodule Kitsulan.Identity.V1.RegenerateBackupCodesResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RegenerateBackupCodesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :backup_codes, 1, repeated: true, type: :string, json_name: "backupCodes"
end

defmodule Kitsulan.Identity.V1.DisableTotpRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DisableTotpRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Identity.V1.DisableTotpResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DisableTotpResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.UpdateProfileRequest do
  @moduledoc """
  Незаданное поле не меняется. Правила — как у `RegisterRequest`.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.UpdateProfileRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :username, 1, proto3_optional: true, type: :string
  field :display_name, 2, proto3_optional: true, type: :string, json_name: "displayName"
  field :avatar_blake3, 3, proto3_optional: true, type: :bytes, json_name: "avatarBlake3"
  field :banner_blake3, 4, proto3_optional: true, type: :bytes, json_name: "bannerBlake3"
  field :bio, 5, proto3_optional: true, type: :string
  field :pronouns, 6, proto3_optional: true, type: :string
  field :accent_color, 7, proto3_optional: true, type: :int32, json_name: "accentColor"
  field :timezone, 8, proto3_optional: true, type: :string

  field :timezone_privacy_flags, 9,
    proto3_optional: true,
    type: :uint32,
    json_name: "timezonePrivacyFlags"

  field :hide_admin_badge, 10, proto3_optional: true, type: :bool, json_name: "hideAdminBadge"

  field :hidden_instance_badges, 11,
    type: Kitsulan.Identity.V1.HiddenInstanceBadges,
    json_name: "hiddenInstanceBadges"

  field :mention_flags, 12, proto3_optional: true, type: :uint32, json_name: "mentionFlags"
end

defmodule Kitsulan.Identity.V1.HiddenInstanceBadges do
  use Protobuf,
    full_name: "kitsulan.identity.v1.HiddenInstanceBadges",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ids, 1, repeated: true, type: :fixed64
end

defmodule Kitsulan.Identity.V1.InstanceBadge do
  use Protobuf,
    full_name: "kitsulan.identity.v1.InstanceBadge",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :name, 2, type: :string
  field :description, 3, type: :string
  field :image_key, 4, type: :string, json_name: "imageKey"
end

defmodule Kitsulan.Identity.V1.SetUserNoteRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetUserNoteRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :target_id, 1, type: :fixed64, json_name: "targetId"
  field :note, 2, type: :string
end

defmodule Kitsulan.Identity.V1.SetUserNoteResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetUserNoteResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetUserProfileRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetUserProfileRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Identity.V1.GetUserProfileResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetUserProfileResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :about, 2, type: Kitsulan.Identity.V1.ProfileAbout

  field :mutual_friends, 3,
    repeated: true,
    type: Kitsulan.Identity.V1.User,
    json_name: "mutualFriends"

  field :timezone_offset, 4, proto3_optional: true, type: :sint32, json_name: "timezoneOffset"
  field :guild_profile, 5, type: Kitsulan.Identity.V1.GuildProfile, json_name: "guildProfile"
  field :connections, 6, repeated: true, type: Kitsulan.Identity.V1.ProfileConnection
  field :profile_limited, 7, type: :bool, json_name: "profileLimited"

  field :mutual_guilds, 8,
    repeated: true,
    type: Kitsulan.Identity.V1.MutualGuild,
    json_name: "mutualGuilds"
end

defmodule Kitsulan.Identity.V1.MutualGuild do
  use Protobuf,
    full_name: "kitsulan.identity.v1.MutualGuild",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :nickname, 2, type: :string
end

defmodule Kitsulan.Identity.V1.GuildProfile do
  @moduledoc """
  Пустые поля наследуют значения основного профиля. Аватар — в guild.v1.Member.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.GuildProfile",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :bio, 1, type: :string
  field :pronouns, 2, type: :string
  field :accent_color, 3, proto3_optional: true, type: :uint32, json_name: "accentColor"
  field :banner_blake3, 4, type: :bytes, json_name: "bannerBlake3"
end

defmodule Kitsulan.Identity.V1.ProfileAbout do
  @moduledoc """
  «О себе» и местоимения (Р293) — не в карточке `User`, которая едет с каждым
  сообщением и участником: чужие — по запросу (`GetUserProfile`), когда
  открывают профиль; свои — в `Account`, `Synced` и ответе `UpdateProfile`.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.ProfileAbout",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :bio, 1, type: :string
  field :pronouns, 2, type: :string
  field :accent_color, 3, proto3_optional: true, type: :uint32, json_name: "accentColor"
  field :timezone, 4, proto3_optional: true, type: :string

  field :timezone_privacy_flags, 5,
    proto3_optional: true,
    type: :uint32,
    json_name: "timezonePrivacyFlags"

  field :admin_badge_visible, 6, type: :bool, json_name: "adminBadgeVisible"
  field :hide_admin_badge, 7, proto3_optional: true, type: :bool, json_name: "hideAdminBadge"

  field :instance_badges, 8,
    repeated: true,
    type: Kitsulan.Identity.V1.InstanceBadge,
    json_name: "instanceBadges"

  field :hidden_instance_badge_ids, 9,
    repeated: true,
    type: :fixed64,
    json_name: "hiddenInstanceBadgeIds"
end

defmodule Kitsulan.Identity.V1.RequestProfileImageUploadRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RequestProfileImageUploadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :kind, 1, type: Kitsulan.Identity.V1.ProfileImageKind, enum: true
  field :size_bytes, 2, type: :uint64, json_name: "sizeBytes"
  field :guild_id, 3, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Identity.V1.RequestProfileImageUploadResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RequestProfileImageUploadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :upload_url, 1, type: :string, json_name: "uploadUrl"
  field :passport, 2, type: :string
  field :max_bytes, 3, type: :uint64, json_name: "maxBytes"
  field :expires_at_ms, 4, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Identity.V1.GetProfileImagesTicketRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetProfileImagesTicketRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetProfileImagesTicketResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetProfileImagesTicketResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ticket, 1, type: Kitsulan.Identity.V1.ProfileImagesTicket
end

defmodule Kitsulan.Identity.V1.ProfileImagesTicket do
  @moduledoc """
  Билет на чтение аватаров и баннеров (`kitsulan:instance`, Р22).
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.ProfileImagesTicket",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blob_url, 1, type: :string, json_name: "blobUrl"
  field :passport, 2, type: :string
  field :expires_at_ms, 3, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Identity.V1.UpdateProfileResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.UpdateProfileResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :about, 2, type: Kitsulan.Identity.V1.ProfileAbout
end

defmodule Kitsulan.Identity.V1.DisableAccountRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DisableAccountRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :password, 1, type: :string
  field :totp, 2, type: :string
end

defmodule Kitsulan.Identity.V1.DisableAccountResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DisableAccountResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ReactivateAccountRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ReactivateAccountRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ticket, 1, type: :string
end

defmodule Kitsulan.Identity.V1.ReactivateAccountResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ReactivateAccountResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :session, 1, type: Kitsulan.Identity.V1.Session
end

defmodule Kitsulan.Identity.V1.ExportAccountRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ExportAccountRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :password, 1, type: :string
  field :totp, 2, type: :string
  field :cursor, 3, type: :string
end

defmodule Kitsulan.Identity.V1.ExportAccountResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ExportAccountResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :account_json, 1, type: :string, json_name: "accountJson"
  field :messages_json, 2, type: :string, json_name: "messagesJson"
  field :next_cursor, 3, type: :string, json_name: "nextCursor"
end

defmodule Kitsulan.Identity.V1.DeleteAccountRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DeleteAccountRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :confirmation, 0

  field :password, 1, type: :string, oneof: 0
  field :passkey, 2, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
end

defmodule Kitsulan.Identity.V1.DeleteAccountResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DeleteAccountResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :deletion_at_ms, 1, type: :int64, json_name: "deletionAtMs"
end

defmodule Kitsulan.Identity.V1.AccountDeletionBlocked do
  @moduledoc """
  Почему удалить нельзя (`details` ошибки FAILED_PRECONDITION у `DeleteAccount`).
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.AccountDeletionBlocked",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :owned_guild_ids, 1, repeated: true, type: :fixed64, json_name: "ownedGuildIds"
  field :last_admin, 2, type: :bool, json_name: "lastAdmin"
end

defmodule Kitsulan.Identity.V1.ChangePasswordRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ChangePasswordRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :confirmation, 0

  field :current_password, 1, type: :string, json_name: "currentPassword", oneof: 0
  field :passkey, 3, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
  field :new_password, 2, type: :string, json_name: "newPassword"
end

defmodule Kitsulan.Identity.V1.ChangePasswordResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ChangePasswordResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :revoked_devices, 1, type: :uint32, json_name: "revokedDevices"
end

defmodule Kitsulan.Identity.V1.SetNotificationPrivacyRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetNotificationPrivacyRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :level, 1, type: Kitsulan.Identity.V1.NotificationPreview, enum: true
end

defmodule Kitsulan.Identity.V1.SetNotificationPrivacyResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetNotificationPrivacyResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetWebPushRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetWebPushRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetWebPushResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetWebPushResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :application_server_key, 1, type: :bytes, json_name: "applicationServerKey"
  field :subscribed, 2, type: :bool
  field :preview, 3, type: :bool
  field :endpoint_digest, 4, type: :bytes, json_name: "endpointDigest"
  field :unified_push_available, 5, type: :bool, json_name: "unifiedPushAvailable"
  field :level, 6, type: Kitsulan.Identity.V1.NotificationPreview, enum: true
end

defmodule Kitsulan.Identity.V1.SetWebPushRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetWebPushRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :enabled, 1, type: :bool
  field :endpoint, 2, type: :string
  field :p256dh, 3, type: :bytes
  field :auth, 4, type: :bytes
  field :application_server_key, 5, type: :bytes, json_name: "applicationServerKey"
  field :preview, 6, type: :bool
  field :unified_push, 7, type: :bool, json_name: "unifiedPush"
  field :challenge, 8, type: :string
  field :level, 9, type: Kitsulan.Identity.V1.NotificationPreview, enum: true
end

defmodule Kitsulan.Identity.V1.SetWebPushResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetWebPushResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :confirmation_required, 1, type: :bool, json_name: "confirmationRequired"
end

defmodule Kitsulan.Identity.V1.ListDevicesRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListDevicesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ListDevicesResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListDevicesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :devices, 1, repeated: true, type: Kitsulan.Identity.V1.Device
end

defmodule Kitsulan.Identity.V1.RevokeDeviceRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RevokeDeviceRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :device_id, 1, type: :fixed64, json_name: "deviceId"
end

defmodule Kitsulan.Identity.V1.RevokeDeviceResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RevokeDeviceResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.StartLoginHandoffRequest do
  @moduledoc """
  --- Вход с другого устройства (Ш5.5, Р29) ---
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.StartLoginHandoffRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :device_name, 1, type: :string, json_name: "deviceName"
  field :client, 2, type: Kitsulan.Common.V1.ClientInfo
end

defmodule Kitsulan.Identity.V1.StartLoginHandoffResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.StartLoginHandoffResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :poll_secret, 2, type: :string, json_name: "pollSecret"
  field :expires_at_ms, 3, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Identity.V1.PollLoginHandoffRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.PollLoginHandoffRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :poll_secret, 2, type: :string, json_name: "pollSecret"
end

defmodule Kitsulan.Identity.V1.PollLoginHandoffResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.PollLoginHandoffResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :status, 1, type: Kitsulan.Identity.V1.LoginHandoffStatus, enum: true
  field :user, 2, type: Kitsulan.Identity.V1.User
  field :session, 3, type: Kitsulan.Identity.V1.Session
end

defmodule Kitsulan.Identity.V1.CancelLoginHandoffRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.CancelLoginHandoffRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :poll_secret, 2, type: :string, json_name: "pollSecret"
end

defmodule Kitsulan.Identity.V1.CancelLoginHandoffResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.CancelLoginHandoffResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetLoginHandoffRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetLoginHandoffRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Identity.V1.GetLoginHandoffResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetLoginHandoffResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :device_name, 1, type: :string, json_name: "deviceName"
  field :client, 2, type: Kitsulan.Common.V1.ClientInfo
  field :remote_ip, 3, type: :string, json_name: "remoteIp"
  field :started_at_ms, 4, type: :int64, json_name: "startedAtMs"
  field :expires_at_ms, 5, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Identity.V1.ApproveLoginHandoffRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ApproveLoginHandoffRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Identity.V1.ApproveLoginHandoffResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ApproveLoginHandoffResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.DenyLoginHandoffRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DenyLoginHandoffRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Identity.V1.DenyLoginHandoffResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DenyLoginHandoffResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.PasskeyAssertion do
  @moduledoc """
  Ответ ключа на вызов ядра (WebAuthn `AuthenticatorAssertionResponse`): байты
  как их отдал браузер.
  --- Passkey (Ш5.5, Р29) ---
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.PasskeyAssertion",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :challenge, 1, type: :bytes
  field :credential_id, 2, type: :bytes, json_name: "credentialId"
  field :client_data_json, 3, type: :bytes, json_name: "clientDataJson"
  field :authenticator_data, 4, type: :bytes, json_name: "authenticatorData"
  field :signature, 5, type: :bytes
  field :user_handle, 6, type: :bytes, json_name: "userHandle"
end

defmodule Kitsulan.Identity.V1.PasskeyRequestOptions do
  @moduledoc """
  Варианты для `navigator.credentials.get`.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.PasskeyRequestOptions",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :challenge, 1, type: :bytes
  field :rp_id, 2, type: :string, json_name: "rpId"
  field :timeout_ms, 3, type: :uint32, json_name: "timeoutMs"
  field :allow_credential_ids, 4, repeated: true, type: :bytes, json_name: "allowCredentialIds"
end

defmodule Kitsulan.Identity.V1.GetPasskeyRegistrationOptionsRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetPasskeyRegistrationOptionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetPasskeyRegistrationOptionsResponse do
  @moduledoc """
  Варианты для `navigator.credentials.create`: ключ, который хранит себя сам
  (resident key), с проверкой человека, без аттестации.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.GetPasskeyRegistrationOptionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :challenge, 1, type: :bytes
  field :rp_id, 2, type: :string, json_name: "rpId"
  field :rp_name, 3, type: :string, json_name: "rpName"
  field :user_handle, 4, type: :bytes, json_name: "userHandle"
  field :user_name, 5, type: :string, json_name: "userName"
  field :user_display_name, 6, type: :string, json_name: "userDisplayName"
  field :timeout_ms, 7, type: :uint32, json_name: "timeoutMs"

  field :exclude_credential_ids, 8,
    repeated: true,
    type: :bytes,
    json_name: "excludeCredentialIds"
end

defmodule Kitsulan.Identity.V1.RegisterPasskeyRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RegisterPasskeyRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :confirmation, 0

  field :challenge, 1, type: :bytes
  field :client_data_json, 2, type: :bytes, json_name: "clientDataJson"
  field :attestation_object, 3, type: :bytes, json_name: "attestationObject"
  field :label, 4, type: :string
  field :password, 5, type: :string, oneof: 0
  field :passkey, 6, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
end

defmodule Kitsulan.Identity.V1.RegisterPasskeyResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RegisterPasskeyResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :credential, 1, type: Kitsulan.Identity.V1.Credential
end

defmodule Kitsulan.Identity.V1.RenamePasskeyRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RenamePasskeyRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :credential_id, 1, type: :fixed64, json_name: "credentialId"
  field :label, 2, type: :string
end

defmodule Kitsulan.Identity.V1.RenamePasskeyResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RenamePasskeyResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :credential, 1, type: Kitsulan.Identity.V1.Credential
end

defmodule Kitsulan.Identity.V1.DeletePasskeyRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DeletePasskeyRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :confirmation, 0

  field :credential_id, 1, type: :fixed64, json_name: "credentialId"
  field :password, 2, type: :string, oneof: 0
  field :passkey, 3, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
end

defmodule Kitsulan.Identity.V1.DeletePasskeyResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.DeletePasskeyResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetPasskeyLoginOptionsRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetPasskeyLoginOptionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ticket, 1, type: :string
end

defmodule Kitsulan.Identity.V1.GetPasskeyLoginOptionsResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetPasskeyLoginOptionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :options, 1, type: Kitsulan.Identity.V1.PasskeyRequestOptions
end

defmodule Kitsulan.Identity.V1.LoginWithPasskeyRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.LoginWithPasskeyRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :assertion, 1, type: Kitsulan.Identity.V1.PasskeyAssertion
  field :device_name, 2, type: :string, json_name: "deviceName"
  field :client, 3, type: Kitsulan.Common.V1.ClientInfo
end

defmodule Kitsulan.Identity.V1.LoginWithPasskeyResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.LoginWithPasskeyResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :session, 2, type: Kitsulan.Identity.V1.Session
end

defmodule Kitsulan.Identity.V1.GetPasskeyConfirmOptionsRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetPasskeyConfirmOptionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetPasskeyConfirmOptionsResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetPasskeyConfirmOptionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :options, 1, type: Kitsulan.Identity.V1.PasskeyRequestOptions
end

defmodule Kitsulan.Identity.V1.PasskeyCreationOptions do
  @moduledoc """
  Варианты для `navigator.credentials.create` — те же, что в
  `GetPasskeyRegistrationOptionsResponse`.
  --- Ответ ключа через ядро (Р334) ---
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.PasskeyCreationOptions",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :challenge, 1, type: :bytes
  field :rp_id, 2, type: :string, json_name: "rpId"
  field :rp_name, 3, type: :string, json_name: "rpName"
  field :user_handle, 4, type: :bytes, json_name: "userHandle"
  field :user_name, 5, type: :string, json_name: "userName"
  field :user_display_name, 6, type: :string, json_name: "userDisplayName"
  field :timeout_ms, 7, type: :uint32, json_name: "timeoutMs"

  field :exclude_credential_ids, 8,
    repeated: true,
    type: :bytes,
    json_name: "excludeCredentialIds"
end

defmodule Kitsulan.Identity.V1.PasskeyAttestation do
  @moduledoc """
  Ответ ключа на `navigator.credentials.create`
  (`AuthenticatorAttestationResponse`): байты как их отдал браузер.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.PasskeyAttestation",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :challenge, 1, type: :bytes
  field :credential_id, 2, type: :bytes, json_name: "credentialId"
  field :client_data_json, 3, type: :bytes, json_name: "clientDataJson"
  field :attestation_object, 4, type: :bytes, json_name: "attestationObject"
  field :transports, 5, repeated: true, type: :string
end

defmodule Kitsulan.Identity.V1.StartPasskeyRelayRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.StartPasskeyRelayRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :options, 0

  field :request, 1, type: Kitsulan.Identity.V1.PasskeyRequestOptions, oneof: 0
  field :creation, 2, type: Kitsulan.Identity.V1.PasskeyCreationOptions, oneof: 0
  field :device_name, 3, type: :string, json_name: "deviceName"
  field :client, 4, type: Kitsulan.Common.V1.ClientInfo
end

defmodule Kitsulan.Identity.V1.StartPasskeyRelayResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.StartPasskeyRelayResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :poll_secret, 2, type: :string, json_name: "pollSecret"
  field :expires_at_ms, 3, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Identity.V1.PollPasskeyRelayRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.PollPasskeyRelayRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :poll_secret, 2, type: :string, json_name: "pollSecret"
end

defmodule Kitsulan.Identity.V1.PollPasskeyRelayResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.PollPasskeyRelayResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :response, 0

  field :status, 1, type: Kitsulan.Identity.V1.PasskeyRelayStatus, enum: true
  field :assertion, 2, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
  field :attestation, 3, type: Kitsulan.Identity.V1.PasskeyAttestation, oneof: 0
end

defmodule Kitsulan.Identity.V1.CancelPasskeyRelayRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.CancelPasskeyRelayRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
  field :poll_secret, 2, type: :string, json_name: "pollSecret"
end

defmodule Kitsulan.Identity.V1.CancelPasskeyRelayResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.CancelPasskeyRelayResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.GetPasskeyRelayRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetPasskeyRelayRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :code, 1, type: :string
end

defmodule Kitsulan.Identity.V1.GetPasskeyRelayResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.GetPasskeyRelayResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :options, 0

  field :request, 1, type: Kitsulan.Identity.V1.PasskeyRequestOptions, oneof: 0
  field :creation, 2, type: Kitsulan.Identity.V1.PasskeyCreationOptions, oneof: 0
  field :device_name, 3, type: :string, json_name: "deviceName"
  field :client, 4, type: Kitsulan.Common.V1.ClientInfo
  field :remote_ip, 5, type: :string, json_name: "remoteIp"
  field :same_address, 6, type: :bool, json_name: "sameAddress"
  field :started_at_ms, 7, type: :int64, json_name: "startedAtMs"
  field :expires_at_ms, 8, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Identity.V1.CompletePasskeyRelayRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.CompletePasskeyRelayRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :response, 0

  field :code, 1, type: :string
  field :assertion, 2, type: Kitsulan.Identity.V1.PasskeyAssertion, oneof: 0
  field :attestation, 3, type: Kitsulan.Identity.V1.PasskeyAttestation, oneof: 0
end

defmodule Kitsulan.Identity.V1.CompletePasskeyRelayResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.CompletePasskeyRelayResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ProfileConnection do
  @moduledoc """
  Подтверждённая привязка для показа в профиле. Учетные данные не передаются.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.ProfileConnection",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :provider, 2, type: :string
  field :name, 3, type: :string
  field :url, 4, type: :string
  field :visibility_flags, 5, type: :uint32, json_name: "visibilityFlags"
  field :sort_order, 6, type: :uint32, json_name: "sortOrder"
end

defmodule Kitsulan.Identity.V1.ListConnectionsRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListConnectionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ListConnectionsResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListConnectionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :connections, 1, repeated: true, type: Kitsulan.Identity.V1.ProfileConnection
end

defmodule Kitsulan.Identity.V1.UpdateConnectionRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.UpdateConnectionRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :visibility_flags, 2, proto3_optional: true, type: :uint32, json_name: "visibilityFlags"
end

defmodule Kitsulan.Identity.V1.UpdateConnectionResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.UpdateConnectionResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.RemoveConnectionRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RemoveConnectionRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
end

defmodule Kitsulan.Identity.V1.RemoveConnectionResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.RemoveConnectionResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ReorderConnectionsRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ReorderConnectionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ids, 1, repeated: true, type: :fixed64
end

defmodule Kitsulan.Identity.V1.ReorderConnectionsResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ReorderConnectionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.BeginSsoLoginRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.BeginSsoLoginRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :provider_id, 1, type: :string, json_name: "providerId"
end

defmodule Kitsulan.Identity.V1.BeginSsoLoginResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.BeginSsoLoginResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :authorize_url, 1, type: :string, json_name: "authorizeUrl"
  field :secret, 2, type: :string
end

defmodule Kitsulan.Identity.V1.FinishSsoLoginRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.FinishSsoLoginRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :secret, 1, type: :string
  field :code, 2, type: :string
  field :device_name, 3, type: :string, json_name: "deviceName"
  field :client, 4, type: Kitsulan.Common.V1.ClientInfo
  field :email_code, 5, type: :string, json_name: "emailCode"
  field :totp, 6, type: :string
  field :passkey, 7, type: Kitsulan.Identity.V1.PasskeyAssertion
end

defmodule Kitsulan.Identity.V1.FinishSsoLoginResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.FinishSsoLoginResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :session, 2, type: Kitsulan.Identity.V1.Session
  field :email_code_required, 3, type: :bool, json_name: "emailCodeRequired"
  field :totp_required, 4, type: :bool, json_name: "totpRequired"

  field :passkey_options, 5,
    type: Kitsulan.Identity.V1.PasskeyRequestOptions,
    json_name: "passkeyOptions"

  field :backup_allowed, 6, type: :bool, json_name: "backupAllowed"
end

defmodule Kitsulan.Identity.V1.ListSsoConnectionsRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListSsoConnectionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.ListSsoConnectionsResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.ListSsoConnectionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :connections, 1, repeated: true, type: Kitsulan.Identity.V1.SsoConnection
end

defmodule Kitsulan.Identity.V1.SsoConnection do
  @moduledoc """
  Только для владельца. Адрес почты и subject провайдера не передаются.
  """

  use Protobuf,
    full_name: "kitsulan.identity.v1.SsoConnection",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :provider_id, 2, type: :string, json_name: "providerId"
  field :name, 3, type: :string
  field :enabled, 4, type: :bool
  field :available, 5, type: :bool
end

defmodule Kitsulan.Identity.V1.SetSsoLoginRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetSsoLoginRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :enabled, 2, type: :bool
  field :password, 3, type: :string
  field :totp, 4, type: :string
end

defmodule Kitsulan.Identity.V1.SetSsoLoginResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.SetSsoLoginResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Identity.V1.BeginOAuthConnectionRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.BeginOAuthConnectionRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :provider_id, 1, type: :string, json_name: "providerId"
end

defmodule Kitsulan.Identity.V1.BeginOAuthConnectionResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.BeginOAuthConnectionResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :authorize_url, 1, type: :string, json_name: "authorizeUrl"
end

defmodule Kitsulan.Identity.V1.BeginDomainConnectionRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.BeginDomainConnectionRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :domain, 1, type: :string
end

defmodule Kitsulan.Identity.V1.BeginDomainConnectionResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.BeginDomainConnectionResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :domain, 1, type: :string
  field :token, 2, type: :string
  field :initiation_token, 3, type: :string, json_name: "initiationToken"
end

defmodule Kitsulan.Identity.V1.VerifyDomainConnectionRequest do
  use Protobuf,
    full_name: "kitsulan.identity.v1.VerifyDomainConnectionRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :initiation_token, 1, type: :string, json_name: "initiationToken"
end

defmodule Kitsulan.Identity.V1.VerifyDomainConnectionResponse do
  use Protobuf,
    full_name: "kitsulan.identity.v1.VerifyDomainConnectionResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :connection, 1, type: Kitsulan.Identity.V1.ProfileConnection
end
