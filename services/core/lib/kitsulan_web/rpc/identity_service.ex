defmodule KitsulanWeb.Rpc.IdentityService do
  @moduledoc "Вызовы `kitsulan.identity.v1.IdentityService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.identity.v1.IdentityService"

  alias Kitsulan.{Identity, Profiles, Registration}
  alias Kitsulan.Identity.{SecondFactor, Username}
  alias Kitsulan.Identity.V1, as: V1
  alias KitsulanWeb.Rpc.{Limits, Proto}

  rpc "Register", V1.RegisterRequest, V1.RegisterResponse, auth: :none
  rpc "Login", V1.LoginRequest, V1.LoginResponse, auth: :none

  rpc "LoginSecondFactor", V1.LoginSecondFactorRequest, V1.LoginSecondFactorResponse, auth: :none
  rpc "RecoverWithCode", V1.RecoverWithCodeRequest, V1.RecoverWithCodeResponse, auth: :none
  rpc "Logout", V1.LogoutRequest, V1.LogoutResponse
  rpc "GetAccount", V1.GetAccountRequest, V1.GetAccountResponse

  rpc "RegenerateRecoveryCodes",
      V1.RegenerateRecoveryCodesRequest,
      V1.RegenerateRecoveryCodesResponse

  rpc "EnableTotp", V1.EnableTotpRequest, V1.EnableTotpResponse
  rpc "DisableTotp", V1.DisableTotpRequest, V1.DisableTotpResponse
  rpc "UpdateProfile", V1.UpdateProfileRequest, V1.UpdateProfileResponse
  rpc "ChangePassword", V1.ChangePasswordRequest, V1.ChangePasswordResponse
  rpc "ListDevices", V1.ListDevicesRequest, V1.ListDevicesResponse
  rpc "RevokeDevice", V1.RevokeDeviceRequest, V1.RevokeDeviceResponse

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
         user: Proto.user(account.user),
         session: Proto.session(account.session),
         recovery_codes: account.recovery_codes
       }}
    end
  end

  def login(%V1.LoginRequest{} = request, context) do
    device = Proto.device_attrs(request.device_name, request.client)

    with :ok <- Limits.check(:login, context.remote_ip, Username.normalize(request.username)),
         {:ok, result} <- Identity.login(request.username, request.password, device) do
      case result do
        %{second_factor: challenge} ->
          {:ok,
           %V1.LoginResponse{
             second_factor: %V1.SecondFactorChallenge{
               ticket: challenge.ticket,
               expires_at_ms: Proto.to_ms(challenge.expires_at)
             }
           }}

        %{user: user, session: session} ->
          {:ok, %V1.LoginResponse{user: Proto.user(user), session: Proto.session(session)}}
      end
    end
  end

  def login_second_factor(%V1.LoginSecondFactorRequest{} = request, context) do
    with :ok <- Limits.check(:second_factor, context.remote_ip),
         {:ok, %{user: user, session: session}} <-
           Identity.login_second_factor(request.ticket, request.code) do
      {:ok,
       %V1.LoginSecondFactorResponse{user: Proto.user(user), session: Proto.session(session)}}
    end
  end

  def enable_totp(%V1.EnableTotpRequest{} = request, context) do
    with :ok <- Limits.check(:totp, context.remote_ip, Integer.to_string(context.user.id)),
         {:ok, codes} <-
           SecondFactor.enable(context.user, request.secret, request.code, request.password) do
      {:ok, %V1.EnableTotpResponse{recovery_codes: codes}}
    end
  end

  def disable_totp(%V1.DisableTotpRequest{} = request, context) do
    with :ok <- Limits.check(:totp, context.remote_ip, Integer.to_string(context.user.id)),
         :ok <- SecondFactor.disable(context.user, request.code) do
      {:ok, %V1.DisableTotpResponse{}}
    end
  end

  def recover_with_code(%V1.RecoverWithCodeRequest{} = request, context) do
    device = Proto.device_attrs(request.device_name, request.client)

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
         user: Proto.user(result.user),
         session: Proto.session(result.session),
         recovery_codes_left: result.recovery_codes_left
       }}
    end
  end

  def logout(%V1.LogoutRequest{}, context) do
    :ok = Identity.logout(context.device)
    {:ok, %V1.LogoutResponse{}}
  end

  def get_account(%V1.GetAccountRequest{}, context) do
    account = Identity.account(context.user)

    {:ok,
     %V1.GetAccountResponse{
       account: %V1.Account{
         user: Proto.user(account.user),
         credentials: Enum.map(account.credentials, &Proto.credential/1),
         linked_accounts: [],
         recovery_codes_left: account.recovery_codes_left,
         password_changed_at_ms: Proto.to_ms(account.password_changed_at),
         totp_enabled: Enum.any?(account.credentials, &(&1.kind == :totp))
       }
     }}
  end

  def regenerate_recovery_codes(%V1.RegenerateRecoveryCodesRequest{} = request, context) do
    with :ok <-
           Limits.check(:regenerate_codes, context.remote_ip, Integer.to_string(context.user.id)),
         {:ok, codes} <- Identity.regenerate_recovery_codes(context.user, request.password) do
      {:ok, %V1.RegenerateRecoveryCodesResponse{recovery_codes: codes}}
    end
  end

  def update_profile(%V1.UpdateProfileRequest{} = request, context) do
    attrs = %{username: request.username, display_name: request.display_name}

    with {:ok, user} <- Profiles.update(context.user, attrs) do
      {:ok, %V1.UpdateProfileResponse{user: Proto.user(user)}}
    end
  end

  def change_password(%V1.ChangePasswordRequest{} = request, context) do
    with :ok <-
           Limits.check(:change_password, context.remote_ip, Integer.to_string(context.user.id)),
         {:ok, result} <-
           Identity.change_password(
             context.user,
             context.device,
             request.current_password,
             request.new_password
           ) do
      {:ok, %V1.ChangePasswordResponse{revoked_devices: result.revoked_devices}}
    end
  end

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
end
