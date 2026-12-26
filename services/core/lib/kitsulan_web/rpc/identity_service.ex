defmodule KitsulanWeb.Rpc.IdentityService do
  @moduledoc "Вызовы `kitsulan.identity.v1.IdentityService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.identity.v1.IdentityService"

  alias Kitsulan.{Error, Files, Guilds, Identity, Instance, Profiles, Registration}
  alias Kitsulan.Identity.{Connections, Handoff, PasskeyRelays, Passkeys, SecondFactor, Username}
  alias Kitsulan.Identity.{Email, Sso}
  alias Kitsulan.Identity.V1, as: V1
  alias KitsulanWeb.Rpc.{Limits, Proto}

  rpc "Register", V1.RegisterRequest, V1.RegisterResponse, auth: :none
  rpc "GetEmailStatus", V1.GetEmailStatusRequest, V1.GetEmailStatusResponse
  rpc "BeginEmailChange", V1.BeginEmailChangeRequest, V1.BeginEmailChangeResponse
  rpc "UpdateEmail", V1.UpdateEmailRequest, V1.UpdateEmailResponse
  rpc "RequestEmailReset", V1.RequestEmailResetRequest, V1.RequestEmailResetResponse, auth: :none

  rpc "ResetEmailPassword", V1.ResetEmailPasswordRequest, V1.ResetEmailPasswordResponse,
    auth: :none

  rpc "Login", V1.LoginRequest, V1.LoginResponse, auth: :none

  rpc "LoginSecondFactor", V1.LoginSecondFactorRequest, V1.LoginSecondFactorResponse, auth: :none
  rpc "RecoverWithCode", V1.RecoverWithCodeRequest, V1.RecoverWithCodeResponse, auth: :none
  rpc "Logout", V1.LogoutRequest, V1.LogoutResponse

  rpc "ManageApplicationBot", V1.ManageApplicationBotRequest, V1.ManageApplicationBotResponse
  rpc "ListGuildBots", V1.ListGuildBotsRequest, V1.ListGuildBotsResponse
  rpc "PreviewGuildBot", V1.PreviewGuildBotRequest, V1.PreviewGuildBotResponse
  rpc "InstallGuildBot", V1.InstallGuildBotRequest, V1.InstallGuildBotResponse
  rpc "RemoveGuildBot", V1.RemoveGuildBotRequest, V1.RemoveGuildBotResponse

  alias Kitsulan.OAuth
  rpc "ListOauthApplications", V1.ListOauthApplicationsRequest, V1.ListOauthApplicationsResponse
  rpc "ConfigureOauthClient", V1.ConfigureOauthClientRequest, V1.ConfigureOauthClientResponse
  rpc "PreviewOauthConsent", V1.PreviewOauthConsentRequest, V1.PreviewOauthConsentResponse
  rpc "DecideOauthConsent", V1.DecideOauthConsentRequest, V1.DecideOauthConsentResponse
  rpc "RevokeOauthGrant", V1.RevokeOauthGrantRequest, V1.RevokeOauthGrantResponse

  rpc "ListDeveloperApplications",
      V1.ListDeveloperApplicationsRequest,
      V1.ListDeveloperApplicationsResponse

  rpc "CreateDeveloperApplication",
      V1.CreateDeveloperApplicationRequest,
      V1.CreateDeveloperApplicationResponse

  rpc "RenameDeveloperApplication",
      V1.RenameDeveloperApplicationRequest,
      V1.RenameDeveloperApplicationResponse

  rpc "DeleteDeveloperApplication",
      V1.DeleteDeveloperApplicationRequest,
      V1.DeleteDeveloperApplicationResponse

  rpc "GetAccount", V1.GetAccountRequest, V1.GetAccountResponse

  rpc "RegenerateRecoveryCodes",
      V1.RegenerateRecoveryCodesRequest,
      V1.RegenerateRecoveryCodesResponse

  rpc "SetPasskeySecondFactor",
      V1.SetPasskeySecondFactorRequest,
      V1.SetPasskeySecondFactorResponse

  rpc "RegenerateBackupCodes", V1.RegenerateBackupCodesRequest, V1.RegenerateBackupCodesResponse
  rpc "EnableTotp", V1.EnableTotpRequest, V1.EnableTotpResponse
  rpc "DisableTotp", V1.DisableTotpRequest, V1.DisableTotpResponse
  rpc "BeginSsoLogin", V1.BeginSsoLoginRequest, V1.BeginSsoLoginResponse, auth: :none
  rpc "FinishSsoLogin", V1.FinishSsoLoginRequest, V1.FinishSsoLoginResponse, auth: :none
  rpc "ListSsoConnections", V1.ListSsoConnectionsRequest, V1.ListSsoConnectionsResponse
  rpc "SetSsoLogin", V1.SetSsoLoginRequest, V1.SetSsoLoginResponse
  rpc "BeginOAuthConnection", V1.BeginOAuthConnectionRequest, V1.BeginOAuthConnectionResponse
  rpc "BeginDomainConnection", V1.BeginDomainConnectionRequest, V1.BeginDomainConnectionResponse

  rpc "VerifyDomainConnection",
      V1.VerifyDomainConnectionRequest,
      V1.VerifyDomainConnectionResponse

  rpc "ListConnections", V1.ListConnectionsRequest, V1.ListConnectionsResponse
  rpc "UpdateConnection", V1.UpdateConnectionRequest, V1.UpdateConnectionResponse
  rpc "RemoveConnection", V1.RemoveConnectionRequest, V1.RemoveConnectionResponse
  rpc "ReorderConnections", V1.ReorderConnectionsRequest, V1.ReorderConnectionsResponse
  rpc "SetUserNote", V1.SetUserNoteRequest, V1.SetUserNoteResponse
  rpc "UpdateProfile", V1.UpdateProfileRequest, V1.UpdateProfileResponse
  rpc "GetUserProfile", V1.GetUserProfileRequest, V1.GetUserProfileResponse

  rpc "RequestProfileImageUpload",
      V1.RequestProfileImageUploadRequest,
      V1.RequestProfileImageUploadResponse

  rpc "GetProfileImagesTicket",
      V1.GetProfileImagesTicketRequest,
      V1.GetProfileImagesTicketResponse

  rpc "ChangePassword", V1.ChangePasswordRequest, V1.ChangePasswordResponse

  rpc "SetNotificationPrivacy",
      V1.SetNotificationPrivacyRequest,
      V1.SetNotificationPrivacyResponse

  rpc "GetWebPush", V1.GetWebPushRequest, V1.GetWebPushResponse
  rpc "SetWebPush", V1.SetWebPushRequest, V1.SetWebPushResponse
  rpc "ListDevices", V1.ListDevicesRequest, V1.ListDevicesResponse
  rpc "RevokeDevice", V1.RevokeDeviceRequest, V1.RevokeDeviceResponse
  rpc "DisableAccount", V1.DisableAccountRequest, V1.DisableAccountResponse
  rpc "ReactivateAccount", V1.ReactivateAccountRequest, V1.ReactivateAccountResponse, auth: :none
  rpc "ExportAccount", V1.ExportAccountRequest, V1.ExportAccountResponse
  rpc "DeleteAccount", V1.DeleteAccountRequest, V1.DeleteAccountResponse

  # Вход с другого устройства (Ш5.5): новое устройство — без сессии, подтверждающее — с ней.
  rpc "StartLoginHandoff", V1.StartLoginHandoffRequest, V1.StartLoginHandoffResponse, auth: :none
  rpc "PollLoginHandoff", V1.PollLoginHandoffRequest, V1.PollLoginHandoffResponse, auth: :none

  rpc "CancelLoginHandoff", V1.CancelLoginHandoffRequest, V1.CancelLoginHandoffResponse,
    auth: :none

  rpc "GetLoginHandoff", V1.GetLoginHandoffRequest, V1.GetLoginHandoffResponse
  rpc "ApproveLoginHandoff", V1.ApproveLoginHandoffRequest, V1.ApproveLoginHandoffResponse
  rpc "DenyLoginHandoff", V1.DenyLoginHandoffRequest, V1.DenyLoginHandoffResponse

  # Passkey (Ш5.5): вход — без сессии, свои ключи и подтверждение — с ней.
  rpc "GetPasskeyRegistrationOptions",
      V1.GetPasskeyRegistrationOptionsRequest,
      V1.GetPasskeyRegistrationOptionsResponse

  rpc "RegisterPasskey", V1.RegisterPasskeyRequest, V1.RegisterPasskeyResponse
  rpc "RenamePasskey", V1.RenamePasskeyRequest, V1.RenamePasskeyResponse
  rpc "DeletePasskey", V1.DeletePasskeyRequest, V1.DeletePasskeyResponse

  rpc "GetPasskeyLoginOptions",
      V1.GetPasskeyLoginOptionsRequest,
      V1.GetPasskeyLoginOptionsResponse,
      auth: :none

  rpc "LoginWithPasskey", V1.LoginWithPasskeyRequest, V1.LoginWithPasskeyResponse, auth: :none

  rpc "GetPasskeyConfirmOptions",
      V1.GetPasskeyConfirmOptionsRequest,
      V1.GetPasskeyConfirmOptionsResponse

  rpc "StartPasskeyRelay", V1.StartPasskeyRelayRequest, V1.StartPasskeyRelayResponse, auth: :none
  rpc "PollPasskeyRelay", V1.PollPasskeyRelayRequest, V1.PollPasskeyRelayResponse, auth: :none

  rpc "CancelPasskeyRelay", V1.CancelPasskeyRelayRequest, V1.CancelPasskeyRelayResponse,
    auth: :none

  rpc "GetPasskeyRelay", V1.GetPasskeyRelayRequest, V1.GetPasskeyRelayResponse, auth: :none

  rpc "CompletePasskeyRelay", V1.CompletePasskeyRelayRequest, V1.CompletePasskeyRelayResponse,
    auth: :none

  def register(%V1.RegisterRequest{} = request, context) do
    attrs = %{
      username: request.username,
      password: request.password,
      display_name: request.display_name,
      instance_invite: request.instance_invite,
      device: Proto.device_attrs(request.device_name, request.client)
    }

    with :ok <- Limits.check(:register, context.remote_ip),
         {:ok, account} <- Registration.register(attrs) do
      {:ok,
       %V1.RegisterResponse{
         user: Proto.user(account.user, :own),
         session: Proto.session(account.session),
         recovery_codes: account.recovery_codes
       }}
    end
  end

  def get_email_status(_, ctx),
    do: {:ok, struct!(V1.GetEmailStatusResponse, Email.status(ctx.user.id))}

  def begin_email_change(r, ctx) do
    with :ok <- Limits.check(:email_send, ctx.remote_ip, ctx.user.id),
         :ok <- Limits.check(:email_target, ctx.remote_ip, Email.subject(r.address)),
         :ok <- Email.begin_change(ctx.user.id, r.address, r.password),
         do: {:ok, %V1.BeginEmailChangeResponse{}}
  end

  def update_email(r, ctx) do
    with :ok <- Limits.check(:email_confirm, ctx.remote_ip, ctx.user.id),
         {:ok, status} <- Email.update(ctx.user.id, r),
         do: {:ok, struct!(V1.UpdateEmailResponse, status)}
  end

  def request_email_reset(r, ctx) do
    with :ok <- Limits.check(:email_send, ctx.remote_ip, Email.subject(r.address)),
         :ok <- Email.request_reset(r.address),
         do: {:ok, %V1.RequestEmailResetResponse{}}
  end

  def reset_email_password(r, ctx) do
    with :ok <- Limits.check(:email_confirm, ctx.remote_ip, Email.subject(r.address)),
         :ok <- Email.reset(r),
         do: {:ok, %V1.ResetEmailPasswordResponse{}}
  end

  def login(%V1.LoginRequest{} = request, context) do
    device = Proto.device_attrs(request.device_name, request.client, context.remote_ip)

    with :ok <- Limits.check(:login, context.remote_ip, Email.subject(request.username)),
         {:ok, result} <-
           Identity.login(request.username, request.password, device, request.email_code) do
      case result do
        %{email_code_required: true} ->
          {:ok, %V1.LoginResponse{email_code_required: true}}

        %{second_factor: challenge} ->
          {:ok,
           %V1.LoginResponse{
             second_factor: %V1.SecondFactorChallenge{
               ticket: challenge.ticket,
               totp: challenge.totp,
               passkey: challenge.passkey,
               expires_at_ms: Proto.to_ms(challenge.expires_at)
             }
           }}

        %{user: user, session: session} ->
          {:ok, %V1.LoginResponse{user: Proto.user(user, :own), session: Proto.session(session)}}
      end
    end
  end

  def login_second_factor(%V1.LoginSecondFactorRequest{} = request, context) do
    with :ok <- Limits.check(:second_factor, context.remote_ip),
         {:ok, %{user: user, session: session}} <-
           Identity.login_second_factor(
             request.ticket,
             request.code,
             context.remote_ip,
             request.passkey && Proto.assertion(request.passkey)
           ) do
      {:ok,
       %V1.LoginSecondFactorResponse{
         user: Proto.user(user, :own),
         session: Proto.session(session)
       }}
    end
  end

  def set_passkey_second_factor(r, ctx) do
    with :ok <- passkey_limit(ctx),
         :ok <- Identity.confirm(ctx.user.id, Proto.proof(r.confirmation)),
         {:ok, codes} <- Identity.LoginFactors.set(ctx.user.id, r.enabled) do
      {:ok, %V1.SetPasskeySecondFactorResponse{backup_codes: codes}}
    end
  end

  def regenerate_backup_codes(r, ctx) do
    with :ok <- Limits.check(:regenerate_codes, ctx.remote_ip, Integer.to_string(ctx.user.id)),
         :ok <- Identity.confirm(ctx.user.id, Proto.proof(r.confirmation)),
         {:ok, codes} <- Identity.LoginFactors.regenerate(ctx.user.id) do
      {:ok, %V1.RegenerateBackupCodesResponse{backup_codes: codes}}
    end
  end

  def enable_totp(%V1.EnableTotpRequest{} = request, context) do
    with :ok <- Limits.check(:totp, context.remote_ip, Integer.to_string(context.user.id)),
         {:ok, codes} <-
           SecondFactor.enable(
             context.user,
             request.secret,
             request.code,
             Proto.proof(request.confirmation)
           ) do
      {:ok, %V1.EnableTotpResponse{backup_codes: codes}}
    end
  end

  def disable_totp(%V1.DisableTotpRequest{} = request, context) do
    with :ok <- Limits.check(:totp, context.remote_ip, Integer.to_string(context.user.id)),
         :ok <- SecondFactor.disable(context.user, request.code) do
      {:ok, %V1.DisableTotpResponse{}}
    end
  end

  def recover_with_code(%V1.RecoverWithCodeRequest{} = request, context) do
    device = Proto.device_attrs(request.device_name, request.client, context.remote_ip)

    with :ok <- Limits.check(:recover, context.remote_ip, Username.normalize(request.username)),
         {:ok, result} <-
           Identity.recover_with_code(
             request.username,
             request.recovery_code,
             request.new_password,
             device
           ) do
      {:ok,
       %V1.RecoverWithCodeResponse{
         user: Proto.user(result.user, :own),
         session: Proto.session(result.session),
         recovery_codes_left: result.recovery_codes_left
       }}
    end
  end

  def logout(%V1.LogoutRequest{}, context) do
    :ok = Identity.logout(context.device)
    {:ok, %V1.LogoutResponse{}}
  end

  def manage_application_bot(request, context) do
    with {:ok, token} <- Kitsulan.Bots.manage(context.user.id, request) do
      if request.action in [:BOT_ACTION_ROTATE, :BOT_ACTION_REVOKE],
        do: Kitsulan.BotEvents.refresh(request.application_id)

      {:ok, %V1.ManageApplicationBotResponse{token: token}}
    end
  end

  def list_guild_bots(request, context) do
    with {:ok, rows} <- Kitsulan.Bots.guild(context.user.id, :list, request) do
      installations =
        Enum.map(rows, fn row ->
          %V1.GuildBot{
            bot: struct!(V1.ApplicationBot, row.bot),
            send: row.send,
            history: row.history,
            live: row.live,
            thread_send: row.thread_send,
            role_id: row.role_id || 0
          }
        end)

      {:ok, %V1.ListGuildBotsResponse{installations: installations}}
    end
  end

  def preview_guild_bot(request, context) do
    with {:ok, bot} <- Kitsulan.Bots.guild(context.user.id, :preview, request),
         do: {:ok, %V1.PreviewGuildBotResponse{bot: struct!(V1.ApplicationBot, bot)}}
  end

  def install_guild_bot(request, context) do
    with {:ok, :ok} <- Kitsulan.Bots.guild(context.user.id, :install, request),
         do: {:ok, %V1.InstallGuildBotResponse{}}
  end

  def remove_guild_bot(request, context) do
    with {:ok, :ok} <- Kitsulan.Bots.guild(context.user.id, :remove, request),
         do: {:ok, %V1.RemoveGuildBotResponse{}}
  end

  def list_oauth_applications(_, %{user: u}) do
    {:ok,
     %V1.ListOauthApplicationsResponse{
       clients: Enum.map(OAuth.clients(u.id), &struct!(V1.OauthClient, &1)),
       grants: Enum.map(OAuth.grants(u.id), &struct!(V1.OauthGrant, &1))
     }}
  end

  def configure_oauth_client(req, %{user: u}) do
    with {:ok, secret} <- OAuth.configure(u.id, req),
         do: {:ok, %V1.ConfigureOauthClientResponse{client_secret: secret}}
  end

  def preview_oauth_consent(req, %{user: u}) do
    with {:ok, data} <- OAuth.consent(u, req),
         do: {:ok, struct!(V1.PreviewOauthConsentResponse, data)}
  end

  def decide_oauth_consent(req, %{user: u}) do
    with {:ok, data} <- OAuth.consent(u, req),
         do: {:ok, struct!(V1.DecideOauthConsentResponse, data)}
  end

  def revoke_oauth_grant(req, %{user: u}) do
    with :ok <- OAuth.revoke(u.id, req.application_id), do: {:ok, %V1.RevokeOauthGrantResponse{}}
  end

  def list_developer_applications(_, context) do
    bots = Kitsulan.Bots.owned(context.user.id)
    data = Kitsulan.DeveloperApplications.list(context.user)

    {:ok,
     %V1.ListDeveloperApplicationsResponse{
       applications:
         Enum.map(data.items, fn item ->
           case bots[item.id] do
             nil ->
               application(item)

             {bot, active} ->
               %{application(item) | bot: struct!(V1.ApplicationBot, bot), has_token: active}
           end
         end),
       can_create: data.allowed and length(data.items) < data.limit,
       limit: data.limit
     }}
  end

  def create_developer_application(request, context) do
    with {:ok, app} <- Kitsulan.DeveloperApplications.create(context.user.id, request.name) do
      {:ok, %V1.CreateDeveloperApplicationResponse{application: application(app)}}
    end
  end

  def rename_developer_application(request, context) do
    with {:ok, app} <-
           Kitsulan.DeveloperApplications.rename(
             context.user.id,
             request.application_id,
             request.name
           ) do
      {:ok, %V1.RenameDeveloperApplicationResponse{application: application(app)}}
    end
  end

  def delete_developer_application(request, context) do
    with {:ok, _} <-
           Kitsulan.DeveloperApplications.delete(context.user.id, request.application_id) do
      Kitsulan.BotEvents.refresh(request.application_id)
      {:ok, %V1.DeleteDeveloperApplicationResponse{}}
    end
  end

  defp application(app), do: %V1.DeveloperApplication{application_id: app.id, name: app.name}

  def get_account(%V1.GetAccountRequest{}, context) do
    account = Identity.account(context.user)

    {:ok,
     %V1.GetAccountResponse{
       account: %V1.Account{
         user: Proto.user(account.user, :own),
         credentials: Enum.map(account.credentials, &Proto.credential/1),
         linked_accounts: [],
         recovery_codes_left: account.recovery_codes_left,
         password_changed_at_ms: Proto.to_ms(account.password_changed_at),
         passkey_mfa: Identity.LoginFactors.passkey?(context.user.id),
         totp_enabled: Enum.any?(account.credentials, &(&1.kind == :totp)),
         about: Proto.own_profile_about(account.user)
       }
     }}
  end

  def regenerate_recovery_codes(%V1.RegenerateRecoveryCodesRequest{} = request, context) do
    with :ok <-
           Limits.check(:regenerate_codes, context.remote_ip, Integer.to_string(context.user.id)),
         {:ok, codes} <-
           Identity.regenerate_recovery_codes(
             context.user,
             Proto.proof(request.confirmation)
           ) do
      {:ok, %V1.RegenerateRecoveryCodesResponse{recovery_codes: codes}}
    end
  end

  def update_profile(%V1.UpdateProfileRequest{} = request, context) do
    attrs = %{
      username: request.username,
      display_name: request.display_name,
      avatar_blake3: request.avatar_blake3,
      banner_blake3: request.banner_blake3,
      bio: request.bio,
      pronouns: request.pronouns,
      mention_flags: request.mention_flags,
      accent_color: request.accent_color,
      timezone: request.timezone,
      timezone_privacy_flags: request.timezone_privacy_flags,
      hidden_instance_badges:
        request.hidden_instance_badges && request.hidden_instance_badges.ids,
      hide_admin_badge: request.hide_admin_badge
    }

    with {:ok, user} <- Profiles.update(context.user, attrs) do
      {:ok,
       %V1.UpdateProfileResponse{
         user: Proto.user(user, :own),
         about: Proto.own_profile_about(user)
       }}
    end
  end

  def list_sso_connections(_, ctx) do
    rows = Enum.map(Sso.list(ctx.user.id), &struct!(V1.SsoConnection, &1))
    {:ok, %V1.ListSsoConnectionsResponse{connections: rows}}
  end

  def set_sso_login(r, ctx) do
    with :ok <- Limits.check(:change_password, ctx.remote_ip, to_string(ctx.user.id)),
         {:ok, :ok} <- Sso.set(ctx.user.id, r),
         do: {:ok, %V1.SetSsoLoginResponse{}}
  end

  def begin_sso_login(r, ctx) do
    with :ok <- Limits.check(:sso_start, ctx.remote_ip),
         {:ok, attrs} <- Sso.start(r.provider_id),
         do: {:ok, struct!(V1.BeginSsoLoginResponse, attrs)}
  end

  def finish_sso_login(r, ctx) do
    device = Proto.device_attrs(r.device_name, r.client, ctx.remote_ip)

    with :ok <- Limits.check(:sso_finish, ctx.remote_ip, Kitsulan.Secret.hash(r.secret)),
         {:ok, result} <- Sso.finish(r, device, r.passkey && Proto.assertion(r.passkey)) do
      case result do
        %{session: session, user: user} ->
          {:ok,
           %V1.FinishSsoLoginResponse{
             session: Proto.session(session),
             user: Proto.user(user, :own)
           }}

        %{passkey_options: opts} = step when not is_nil(opts) ->
          {:ok,
           struct!(V1.FinishSsoLoginResponse, %{
             step
             | passkey_options: Proto.passkey_options(opts)
           })}

        step ->
          {:ok, struct!(V1.FinishSsoLoginResponse, step)}
      end
    end
  end

  def begin_o_auth_connection(r, ctx) do
    with :ok <- Limits.check(:begin_domain, ctx.remote_ip, to_string(ctx.user.id)),
         {:ok, url} <- Kitsulan.Identity.OAuth.start(ctx.user.id, r.provider_id) do
      {:ok, %V1.BeginOAuthConnectionResponse{authorize_url: url}}
    end
  end

  def begin_domain_connection(r, ctx) do
    with :ok <- Limits.check(:begin_domain, ctx.remote_ip, to_string(ctx.user.id)),
         {:ok, challenge} <- Connections.begin_domain(ctx.user.id, r.domain) do
      {:ok, struct!(V1.BeginDomainConnectionResponse, challenge)}
    end
  end

  def verify_domain_connection(r, ctx) do
    with :ok <- Limits.check(:verify_domain, ctx.remote_ip, to_string(ctx.user.id)),
         {:ok, connection} <- Connections.verify_domain(ctx.user.id, r.initiation_token) do
      {:ok,
       %V1.VerifyDomainConnectionResponse{connection: struct!(V1.ProfileConnection, connection)}}
    end
  end

  defp connections(uid, viewer),
    do: Enum.map(Connections.list(uid, viewer), &struct!(V1.ProfileConnection, &1))

  def list_connections(_, ctx),
    do: {:ok, %V1.ListConnectionsResponse{connections: connections(ctx.user.id, ctx.user.id)}}

  def update_connection(r, ctx) do
    with {:ok, _} <- Connections.update(ctx.user.id, r.id, r.visibility_flags),
         do: {:ok, %V1.UpdateConnectionResponse{}}
  end

  def remove_connection(r, ctx) do
    with {:ok, _} <- Connections.remove(ctx.user.id, r.id),
         do: {:ok, %V1.RemoveConnectionResponse{}}
  end

  def reorder_connections(r, ctx) do
    with {:ok, _} <- Connections.reorder(ctx.user.id, r.ids),
         do: {:ok, %V1.ReorderConnectionsResponse{}}
  end

  def set_user_note(%V1.SetUserNoteRequest{} = request, context) do
    with :ok <- Kitsulan.Identity.UserNotes.set(context.user.id, request.target_id, request.note) do
      {:ok, %V1.SetUserNoteResponse{}}
    end
  end

  # «О себе» и местоимения (Р293) — тому, кто видит человека; иначе его будто нет.
  def get_user_profile(%V1.GetUserProfileRequest{user_id: user_id, guild_id: guild_id}, context) do
    with %Kitsulan.Identity.User{} = user <- Kitsulan.Repo.get(Kitsulan.Identity.User, user_id),
         true <- Profiles.visible?(context.user.id, user_id) do
      mutual =
        Kitsulan.Relationships.Friends.mutual(context.user.id, user_id)
        |> Kitsulan.Messages.Store.users()

      base = %V1.GetUserProfileResponse{
        user: Proto.user(user),
        mutual_guilds:
          Enum.map(Profiles.mutual_guilds(context.user.id, user_id), &struct!(V1.MutualGuild, &1)),
        mutual_friends: Enum.map(mutual, &Proto.user/1)
      }

      if Profiles.full?(context.user.id, user_id) do
        {:ok,
         %{
           base
           | user: Proto.user(user, if(context.user.id == user_id, do: :own, else: :profile)),
             about:
               if(context.user.id == user_id,
                 do: Proto.own_profile_about(user),
                 else: Proto.profile_about(user)
               ),
             connections: connections(user_id, context.user.id),
             guild_profile: guild_profile(guild_id, context.user.id, user_id),
             timezone_offset: Kitsulan.Identity.ProfileDetails.offset(user, context.user.id)
         }}
      else
        {:ok, %{base | profile_limited: true}}
      end
    else
      _ -> {:error, Error.new(:not_found, "пользователь не найден")}
    end
  end

  defp guild_profile(guild_id, viewer, user_id) do
    case Guilds.MemberProfile.fetch(guild_id, viewer, user_id) do
      nil ->
        nil

      profile ->
        %V1.GuildProfile{
          bio: profile.bio || "",
          pronouns: profile.pronouns || "",
          banner_blake3: profile.banner_blake3 || "",
          accent_color: profile.accent_color
        }
    end
  end

  # Картинки сообщества (Р282, Р289): паспорт — с правом поставить их.
  @guild_kinds [
    :PROFILE_IMAGE_KIND_GUILD_ICON,
    :PROFILE_IMAGE_KIND_GUILD_BANNER,
    :PROFILE_IMAGE_KIND_GUILD_SPLASH,
    :PROFILE_IMAGE_KIND_GUILD_EMBED_SPLASH
  ]

  @instance_kinds [:PROFILE_IMAGE_KIND_INSTANCE_ICON, :PROFILE_IMAGE_KIND_INSTANCE_BACKGROUND]
  # Свой эмодзи (Р292): право `manage_expressions` в сообществе и свой предел размера.
  @expression_kinds [:PROFILE_IMAGE_KIND_GUILD_EMOJI, :PROFILE_IMAGE_KIND_GUILD_STICKER]
  # Значок роли (Р292): право `manage_roles`, до 256 КиБ.
  @role_kinds [:PROFILE_IMAGE_KIND_GUILD_ROLE_ICON]

  # Аватар, баннер (30.11, Р22), картинки сообщества (Р282, Р289), визитка инстанса (Р291) и свои
  # эмодзи (Р292): паспорт загрузки одной картинки в `kitsulan:instance`. Картинку сообщества или
  # инстанса — только тому, кто может её поставить: отказ до загрузки.
  def request_profile_image_upload(%V1.RequestProfileImageUploadRequest{} = request, context) do
    max =
      cond do
        request.kind in @expression_kinds -> Kitsulan.Guilds.Expressions.max_bytes()
        request.kind in @role_kinds -> Guilds.role_icon_bytes()
        true -> Instance.limits().max_profile_image_bytes
      end

    kinds = [
      :PROFILE_IMAGE_KIND_AVATAR,
      :PROFILE_IMAGE_KIND_BANNER
      | @guild_kinds ++ @instance_kinds ++ @expression_kinds ++ @role_kinds
    ]

    cond do
      request.kind not in kinds ->
        {:error, Error.invalid("kind", "аватар, баннер, картинка сообщества или инстанса")}

      request.guild_id != 0 and
          request.kind not in (@guild_kinds ++ @expression_kinds ++ @role_kinds) ->
        {:error, Error.invalid("guild_id", "только для картинок сообщества")}

      request.kind in (@expression_kinds ++ @role_kinds) and request.guild_id == 0 ->
        {:error, Error.invalid("guild_id", "эмодзи, стикеры и значки ролей — в сообществе")}

      request.size_bytes == 0 or request.size_bytes > max ->
        {:error, Error.invalid("size_bytes", "картинка не больше #{Files.size_text(max)}")}

      true ->
        with :ok <- may_upload(request, context.user),
             {:ok, upload} <-
               Files.upload(context.user.id, Files.profile_namespace(), request.size_bytes) do
          {:ok,
           %V1.RequestProfileImageUploadResponse{
             upload_url: upload.url,
             passport: upload.passport,
             max_bytes: upload.max_bytes,
             expires_at_ms: upload.expires_at * 1000
           }}
        end
    end
  end

  defp may_upload(%{kind: kind, guild_id: guild_id}, user) when kind in @guild_kinds,
    do: Guilds.may_set_icon(guild_id, user.id)

  defp may_upload(%{kind: kind, guild_id: guild_id}, user) when kind in @expression_kinds,
    do: Guilds.may_upload_expression(guild_id, user.id)

  defp may_upload(%{kind: kind, guild_id: guild_id}, user) when kind in @role_kinds,
    do: Guilds.may_set_role_icon(guild_id, user.id)

  defp may_upload(%{kind: kind}, user) when kind in @instance_kinds do
    if Identity.admin?(user),
      do: :ok,
      else: {:error, Error.new(:permission_denied, "визитку инстанса меняет администратор")}
  end

  defp may_upload(_request, _user), do: :ok

  # Билет на чтение аватаров и баннеров — любому вошедшему человеку инстанса (Р22).
  def get_profile_images_ticket(%V1.GetProfileImagesTicketRequest{}, context) do
    with {:ok, ticket} <- Files.ticket(context.user.id, Files.profile_namespace()) do
      {:ok, %V1.GetProfileImagesTicketResponse{ticket: Proto.profile_images_ticket(ticket)}}
    end
  end

  def change_password(%V1.ChangePasswordRequest{} = request, context) do
    with :ok <-
           Limits.check(:change_password, context.remote_ip, Integer.to_string(context.user.id)),
         {:ok, result} <-
           Identity.change_password(
             context.user,
             context.device,
             Proto.proof(request.confirmation),
             request.new_password
           ) do
      {:ok, %V1.ChangePasswordResponse{revoked_devices: result.revoked_devices}}
    end
  end

  def disable_account(r, ctx) do
    with :ok <- Limits.check(:change_password, ctx.remote_ip, to_string(ctx.user.id)),
         :ok <- Identity.SelfService.disable(ctx.user.id, r),
         do: {:ok, %V1.DisableAccountResponse{}}
  end

  def reactivate_account(r, ctx) do
    with :ok <- Limits.check(:second_factor, ctx.remote_ip),
         {:ok, session} <- Identity.SelfService.reactivate(r.ticket, ctx.remote_ip),
         do: {:ok, %V1.ReactivateAccountResponse{session: Proto.session(session)}}
  end

  def export_account(r, ctx) do
    with :ok <-
           if(r.cursor == "",
             do: Limits.check(:change_password, ctx.remote_ip, to_string(ctx.user.id)),
             else: :ok
           ),
         {:ok, page} <- Identity.Export.page(ctx.user.id, ctx.device.id, r),
         do: {:ok, struct!(V1.ExportAccountResponse, page)}
  end

  # Удаление учётной записи (Р92, Р287): пароль, через срок — надгробие; почему нельзя — в `details`.
  # Перебор паролей держит тот же предел, что у смены пароля.
  def delete_account(%V1.DeleteAccountRequest{} = request, context) do
    with :ok <-
           Limits.check(:change_password, context.remote_ip, Integer.to_string(context.user.id)) do
      case Kitsulan.Identity.Deletion.schedule(
             context.user,
             Proto.proof(request.confirmation)
           ) do
        {:ok, at} ->
          {:ok, %V1.DeleteAccountResponse{deletion_at_ms: DateTime.to_unix(at, :millisecond)}}

        {:error, {:owns_guilds, ids}} ->
          {:error,
           Error.new(:failed_precondition, "сначала передайте или удалите свои сообщества",
             reason: :owns_guilds,
             details: [%V1.AccountDeletionBlocked{owned_guild_ids: ids}]
           )}

        {:error, :last_admin} ->
          {:error,
           Error.new(
             :failed_precondition,
             "вы последний администратор сервера — сначала назначьте другого",
             reason: :last_admin,
             details: [%V1.AccountDeletionBlocked{last_admin: true}]
           )}

        {:error, %Error{}} = error ->
          error
      end
    end
  end

  def set_notification_privacy(r, ctx) do
    with :ok <- Kitsulan.Push.set_level(ctx.device.id, r.level),
         do: {:ok, %V1.SetNotificationPrivacyResponse{}}
  end

  def get_web_push(_, ctx) do
    {:ok, struct!(V1.GetWebPushResponse, Kitsulan.Push.status(ctx.device.id))}
  end

  def set_web_push(r, ctx) do
    with :ok <- push_limit(r, ctx) do
      case Kitsulan.Push.set(ctx.device.id, r) do
        :ok -> {:ok, %V1.SetWebPushResponse{}}
        :confirmation_required -> {:ok, %V1.SetWebPushResponse{confirmation_required: true}}
        error -> error
      end
    end
  end

  defp push_limit(%{enabled: true, unified_push: true, challenge: ""}, ctx) do
    Limits.check(:unified_push, ctx.remote_ip, Integer.to_string(ctx.user.id))
  end

  defp push_limit(_, _), do: :ok

  def list_devices(%V1.ListDevicesRequest{}, context) do
    devices = Identity.list_devices(context.user)

    {:ok,
     %V1.ListDevicesResponse{devices: Enum.map(devices, &Proto.device(&1, context.device.id))}}
  end

  def revoke_device(%V1.RevokeDeviceRequest{device_id: device_id}, context) do
    with :ok <- Identity.revoke_device(context.user, device_id) do
      {:ok, %V1.RevokeDeviceResponse{}}
    end
  end

  # --- Вход с другого устройства (Ш5.5) ---

  def start_login_handoff(%V1.StartLoginHandoffRequest{} = request, context) do
    device = Proto.device_attrs(request.device_name, request.client)

    with :ok <- Limits.check(:handoff_start, context.remote_ip) do
      started = Handoff.start(device, context.remote_ip)

      {:ok,
       %V1.StartLoginHandoffResponse{
         code: started.code,
         poll_secret: started.poll_secret,
         expires_at_ms: Proto.to_ms(started.expires_at)
       }}
    end
  end

  def poll_login_handoff(%V1.PollLoginHandoffRequest{} = request, context) do
    with :ok <- Limits.check(:handoff_poll, context.remote_ip) do
      case Handoff.poll(request.code, request.poll_secret) do
        {:approved, %{user: user, session: session}} ->
          {:ok,
           %V1.PollLoginHandoffResponse{
             status: :LOGIN_HANDOFF_STATUS_APPROVED,
             user: Proto.user(user, :own),
             session: Proto.session(session)
           }}

        status ->
          {:ok, %V1.PollLoginHandoffResponse{status: handoff_status(status)}}
      end
    end
  end

  def cancel_login_handoff(%V1.CancelLoginHandoffRequest{} = request, context) do
    with :ok <- Limits.check(:handoff_poll, context.remote_ip) do
      :ok = Handoff.cancel(request.code, request.poll_secret)
      {:ok, %V1.CancelLoginHandoffResponse{}}
    end
  end

  def get_login_handoff(%V1.GetLoginHandoffRequest{code: code}, context) do
    with :ok <- handoff_limit(context),
         {:ok, row} <- Handoff.view(context.user, code) do
      {:ok,
       %V1.GetLoginHandoffResponse{
         device_name: row.device_name,
         client: Proto.client_info(row.client_kind, row.client_version),
         remote_ip: row.remote_ip,
         started_at_ms: Proto.to_ms(row.inserted_at),
         expires_at_ms: Proto.to_ms(row.expires_at)
       }}
    end
  end

  def approve_login_handoff(%V1.ApproveLoginHandoffRequest{code: code}, context) do
    with :ok <- handoff_limit(context),
         :ok <- Handoff.approve(context.user, context.device, code) do
      {:ok, %V1.ApproveLoginHandoffResponse{}}
    end
  end

  def deny_login_handoff(%V1.DenyLoginHandoffRequest{code: code}, context) do
    with :ok <- handoff_limit(context),
         :ok <- Handoff.deny(context.user, code) do
      {:ok, %V1.DenyLoginHandoffResponse{}}
    end
  end

  defp handoff_limit(context),
    do: Limits.check(:handoff_code, context.remote_ip, Integer.to_string(context.user.id))

  defp handoff_status(:pending), do: :LOGIN_HANDOFF_STATUS_PENDING
  defp handoff_status(:denied), do: :LOGIN_HANDOFF_STATUS_DENIED
  defp handoff_status(:expired), do: :LOGIN_HANDOFF_STATUS_EXPIRED

  # --- Passkey (Ш5.5) ---

  def get_passkey_registration_options(%V1.GetPasskeyRegistrationOptionsRequest{}, context) do
    with :ok <- passkey_limit(context),
         {:ok, options} <- Passkeys.registration_options(context.user) do
      {:ok,
       %V1.GetPasskeyRegistrationOptionsResponse{
         challenge: options.challenge,
         rp_id: options.rp_id,
         rp_name: options.rp_name,
         user_handle: options.user_handle,
         user_name: options.user_name,
         user_display_name: options.user_display_name,
         timeout_ms: options.timeout_ms,
         exclude_credential_ids: options.exclude
       }}
    end
  end

  def register_passkey(%V1.RegisterPasskeyRequest{} = request, context) do
    attrs = %{
      challenge: request.challenge,
      client_data_json: request.client_data_json,
      attestation_object: request.attestation_object,
      label: request.label
    }

    with :ok <- passkey_limit(context),
         :ok <- Identity.confirm(context.user.id, Proto.proof(request.confirmation)),
         {:ok, credential} <- Passkeys.register(context.user, attrs) do
      Identity.announce_security(context.user.id)
      {:ok, %V1.RegisterPasskeyResponse{credential: Proto.credential(credential)}}
    end
  end

  def rename_passkey(%V1.RenamePasskeyRequest{} = request, context) do
    with {:ok, credential} <-
           Passkeys.rename(context.user, request.credential_id, request.label) do
      Identity.announce_security(context.user.id)
      {:ok, %V1.RenamePasskeyResponse{credential: Proto.credential(credential)}}
    end
  end

  def delete_passkey(%V1.DeletePasskeyRequest{} = request, context) do
    with :ok <- passkey_limit(context),
         :ok <- Identity.confirm(context.user.id, Proto.proof(request.confirmation)),
         :ok <- Passkeys.delete(context.user, request.credential_id) do
      Identity.announce_security(context.user.id)
      {:ok, %V1.DeletePasskeyResponse{}}
    end
  end

  def get_passkey_login_options(%V1.GetPasskeyLoginOptionsRequest{ticket: ticket}, context) do
    with :ok <- Limits.check(:passkey_login, context.remote_ip),
         {:ok, options} <-
           if(ticket == "", do: Passkeys.login_options(), else: Identity.factor_options(ticket)) do
      {:ok, %V1.GetPasskeyLoginOptionsResponse{options: Proto.passkey_options(options)}}
    end
  end

  def login_with_passkey(%V1.LoginWithPasskeyRequest{} = request, context) do
    device = Proto.device_attrs(request.device_name, request.client, context.remote_ip)

    with :ok <- Limits.check(:passkey_login, context.remote_ip),
         {:ok, %{user: user, session: session}} <-
           Passkeys.login(Proto.assertion(request.assertion), device) do
      {:ok,
       %V1.LoginWithPasskeyResponse{user: Proto.user(user, :own), session: Proto.session(session)}}
    end
  end

  def get_passkey_confirm_options(%V1.GetPasskeyConfirmOptionsRequest{}, context) do
    with :ok <- passkey_limit(context),
         {:ok, options} <- Passkeys.confirm_options(context.user) do
      {:ok, %V1.GetPasskeyConfirmOptionsResponse{options: Proto.passkey_options(options)}}
    end
  end

  defp passkey_limit(context),
    do: Limits.check(:passkey_manage, context.remote_ip, Integer.to_string(context.user.id))

  # --- Ответ ключа через ядро (Р334) ---

  # Варианты и ответ ключа — небольшие: вызов, имя, до десятка ключей человека.
  @max_relay_options 8 * 1024
  @max_relay_response 16 * 1024

  def start_passkey_relay(%V1.StartPasskeyRelayRequest{} = request, context) do
    device = Proto.device_attrs(request.device_name, request.client)

    with :ok <- Limits.check(:passkey_relay_start, context.remote_ip),
         {:ok, kind, challenge, options} <- relay_options(request.options),
         {:ok, started} <-
           PasskeyRelays.start(kind, challenge, options, device, context.remote_ip) do
      {:ok,
       %V1.StartPasskeyRelayResponse{
         code: started.code,
         poll_secret: started.poll_secret,
         expires_at_ms: Proto.to_ms(started.expires_at)
       }}
    end
  end

  def poll_passkey_relay(%V1.PollPasskeyRelayRequest{} = request, context) do
    with :ok <- Limits.check(:passkey_relay_poll, context.remote_ip) do
      case PasskeyRelays.poll(request.code, request.poll_secret) do
        {:done, kind, response} ->
          {:ok,
           %V1.PollPasskeyRelayResponse{
             status: :PASSKEY_RELAY_STATUS_DONE,
             response: Proto.passkey_relay_response(kind, response)
           }}

        :pending ->
          {:ok, %V1.PollPasskeyRelayResponse{status: :PASSKEY_RELAY_STATUS_PENDING}}

        :expired ->
          {:ok, %V1.PollPasskeyRelayResponse{status: :PASSKEY_RELAY_STATUS_EXPIRED}}
      end
    end
  end

  def cancel_passkey_relay(%V1.CancelPasskeyRelayRequest{} = request, context) do
    with :ok <- Limits.check(:passkey_relay_poll, context.remote_ip) do
      :ok = PasskeyRelays.cancel(request.code, request.poll_secret)
      {:ok, %V1.CancelPasskeyRelayResponse{}}
    end
  end

  def get_passkey_relay(%V1.GetPasskeyRelayRequest{code: code}, context) do
    with :ok <- Limits.check(:passkey_relay_code, context.remote_ip),
         {:ok, row, same_address} <- PasskeyRelays.view(code, context.remote_ip) do
      {:ok,
       %V1.GetPasskeyRelayResponse{
         options: Proto.passkey_relay_options(row.kind, row.options),
         device_name: row.device_name,
         client: Proto.client_info(row.client_kind, row.client_version),
         remote_ip: row.remote_ip,
         same_address: same_address,
         started_at_ms: Proto.to_ms(row.inserted_at),
         expires_at_ms: Proto.to_ms(row.expires_at)
       }}
    end
  end

  def complete_passkey_relay(%V1.CompletePasskeyRelayRequest{} = request, context) do
    with :ok <- Limits.check(:passkey_relay_code, context.remote_ip),
         {:ok, kind, challenge, response} <- relay_response(request.response),
         :ok <- PasskeyRelays.complete(request.code, kind, challenge, response) do
      {:ok, %V1.CompletePasskeyRelayResponse{}}
    end
  end

  defp relay_options({:request, %V1.PasskeyRequestOptions{} = options}),
    do: relay_blob(:get, options.challenge, V1.PasskeyRequestOptions.encode(options), "options")

  defp relay_options({:creation, %V1.PasskeyCreationOptions{} = options}),
    do:
      relay_blob(:create, options.challenge, V1.PasskeyCreationOptions.encode(options), "options")

  defp relay_options(_none),
    do: {:error, Error.invalid("options", "Нужны варианты ключа", reason: :required)}

  defp relay_response({:assertion, %V1.PasskeyAssertion{} = assertion}),
    do: relay_blob(:get, assertion.challenge, V1.PasskeyAssertion.encode(assertion), "response")

  defp relay_response({:attestation, %V1.PasskeyAttestation{} = attestation}),
    do:
      relay_blob(
        :create,
        attestation.challenge,
        V1.PasskeyAttestation.encode(attestation),
        "response"
      )

  defp relay_response(_none),
    do: {:error, Error.invalid("response", "Нужен ответ ключа", reason: :required)}

  defp relay_blob(kind, challenge, blob, field) do
    limit = if field == "options", do: @max_relay_options, else: @max_relay_response

    if byte_size(blob) > limit,
      do:
        {:error,
         Error.invalid(field, "Слишком большой запрос", reason: :too_long, params: %{max: limit})},
      else: {:ok, kind, challenge, IO.iodata_to_binary(blob)}
  end
end
