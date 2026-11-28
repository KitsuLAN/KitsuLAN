defmodule KitsulanWeb.Rpc.InstanceService do
  @moduledoc "Вызовы `kitsulan.instance.v1.InstanceService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.instance.v1.InstanceService"

  alias Kitsulan.{Instance, Registration}
  alias Kitsulan.Instance.V1, as: V1
  alias KitsulanWeb.Rpc.{Limits, Proto}

  rpc "GetInstanceInfo", V1.GetInstanceInfoRequest, V1.GetInstanceInfoResponse, auth: :none
  rpc "SetupInstance", V1.SetupInstanceRequest, V1.SetupInstanceResponse, auth: :none

  rpc "CreateInstanceInvite", V1.CreateInstanceInviteRequest, V1.CreateInstanceInviteResponse,
    auth: :admin,
    idempotency_key: true

  rpc "UpdateInstanceSettings",
      V1.UpdateInstanceSettingsRequest,
      V1.UpdateInstanceSettingsResponse, auth: :admin

  def get_instance_info(%V1.GetInstanceInfoRequest{}, _context) do
    info = Instance.info()

    {:ok,
     %V1.GetInstanceInfoResponse{
       instance: Proto.instance_info(info),
       registration: Proto.registration(info.registration),
       login_providers: [],
       limits: Proto.limits(info.limits),
       min_protocol_version: info.min_protocol_version,
       max_protocol_version: info.max_protocol_version,
       server_time_ms: info.server_time_ms,
       setup_required: info.setup_required,
       static_url: info.static_url,
       files_url: info.files_url
     }}
  end

  def setup_instance(%V1.SetupInstanceRequest{} = request, context) do
    attrs = %{
      setup_code: request.setup_code,
      instance_name: request.instance_name,
      registration: Proto.registration_mode(request.registration),
      admin: %{
        username: request.admin_username,
        password: request.admin_password,
        display_name: request.admin_display_name,
        device: Proto.device_attrs(request.device_name, request.client)
      }
    }

    with :ok <- Limits.check(:setup, context.remote_ip),
         {:ok, %{settings: settings, account: account}} <- Registration.setup_instance(attrs) do
      info = Instance.info()

      {:ok,
       %V1.SetupInstanceResponse{
         instance: Proto.instance_info(info),
         registration: Proto.registration(settings.registration_mode),
         admin: Proto.user(account.user),
         session: Proto.session(account.session),
         recovery_codes: account.recovery_codes
       }}
    end
  end

  def create_instance_invite(%V1.CreateInstanceInviteRequest{} = request, context) do
    {:ok, code, invite} =
      Instance.create_invite(context.user.id, request.expires_in_s, request.max_uses)

    {:ok,
     %V1.CreateInstanceInviteResponse{
       code: code,
       expires_at_ms: Proto.to_ms(invite.expires_at),
       max_uses: invite.max_uses
     }}
  end

  def update_instance_settings(%V1.UpdateInstanceSettingsRequest{} = request, _context) do
    attrs = %{
      name: request.instance_name,
      registration_mode: Proto.registration_mode(request.registration),
      change_log_days: request.change_log_days,
      description: request.description
    }

    with {:ok, settings} <- Instance.update_settings(attrs) do
      {:ok,
       %V1.UpdateInstanceSettingsResponse{
         instance: Proto.instance_info(Instance.info()),
         registration: Proto.registration(settings.registration_mode),
         change_log_days: settings.change_log_days
       }}
    end
  end
end
