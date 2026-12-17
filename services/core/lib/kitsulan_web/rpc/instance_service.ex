defmodule KitsulanWeb.Rpc.InstanceService do
  @moduledoc "Вызовы `kitsulan.instance.v1.InstanceService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.instance.v1.InstanceService"

  alias Kitsulan.{Admin, Instance, Registration}
  alias Kitsulan.Files.Placement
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

  # Правила размещения больших файлов (Ш6е) — только администратору.
  rpc "GetPlacementRules", V1.GetPlacementRulesRequest, V1.GetPlacementRulesResponse, auth: :admin

  rpc "SavePlacementRules", V1.SavePlacementRulesRequest, V1.SavePlacementRulesResponse,
    auth: :admin

  # Люди сервера (Ш9а, Р125) — только администратору; в журнал инстанса (Р149).
  rpc "ListUsers", V1.ListUsersRequest, V1.ListUsersResponse, auth: :admin
  rpc "DeactivateUser", V1.DeactivateUserRequest, V1.DeactivateUserResponse, auth: :admin
  rpc "ReactivateUser", V1.ReactivateUserRequest, V1.ReactivateUserResponse, auth: :admin

  def list_users(%V1.ListUsersRequest{} = r, _context) do
    users = Admin.list_users(r.query, r.limit, r.after_user_id)
    {:ok, %V1.ListUsersResponse{users: Enum.map(users, &instance_user/1)}}
  end

  def deactivate_user(%V1.DeactivateUserRequest{} = r, context) do
    with {:ok, view} <- Admin.deactivate({:rpc, context.user.id}, r.user_id, r.reason),
         do: {:ok, %V1.DeactivateUserResponse{user: instance_user(view)}}
  end

  def reactivate_user(%V1.ReactivateUserRequest{} = r, context) do
    with {:ok, view} <- Admin.reactivate({:rpc, context.user.id}, r.user_id, r.reason),
         do: {:ok, %V1.ReactivateUserResponse{user: instance_user(view)}}
  end

  defp instance_user(view) do
    %V1.InstanceUser{
      user: Proto.user(view.user),
      admin: view.admin,
      deactivated_at_ms: Proto.to_ms(view.deactivated_at),
      created_at_ms: Proto.to_ms(view.created_at),
      last_seen_at_ms: Proto.to_ms(view.last_seen_at),
      devices: view.devices,
      totp_enabled: view.totp
    }
  end

  def get_placement_rules(%V1.GetPlacementRulesRequest{}, _context) do
    %{version: version, rules: rules} = Placement.get()
    {:ok, %V1.GetPlacementRulesResponse{rules: Enum.map(rules, &rule/1), version: version}}
  end

  def save_placement_rules(%V1.SavePlacementRulesRequest{} = request, context) do
    rules = Enum.map(request.rules, &rule_attrs/1)

    with {:ok, %{version: version, rules: rules}} <-
           Placement.save({:rpc, context.user.id}, rules, request.expected_version) do
      {:ok, %V1.SavePlacementRulesResponse{rules: Enum.map(rules, &rule/1), version: version}}
    end
  end

  @builtins %{
    nil => :PLACEMENT_BUILTIN_UNSPECIFIED,
    "default" => :PLACEMENT_BUILTIN_DEFAULT,
    "instance_admin" => :PLACEMENT_BUILTIN_INSTANCE_ADMIN
  }
  @keeps %{
    "days" => :PLACEMENT_KEEP_DAYS,
    "forever" => :PLACEMENT_KEEP_FOREVER,
    "until_swarm_healthy" => :PLACEMENT_KEEP_UNTIL_SWARM_HEALTHY
  }

  defp rule(r) do
    %V1.PlacementRule{
      rule_id: r["id"],
      title: r["title"],
      builtin: @builtins[r["builtin"]],
      guild_id: r["guild_id"] || 0,
      role_id: r["role_id"] || 0,
      channel_id: r["channel_id"] || 0,
      size_above_bytes: r["size_above"] || 0,
      keep: @keeps[r["keep"]],
      keep_days: r["keep_days"] || 0,
      healthy_people: r["healthy_people"],
      outside_quota: r["outside_quota"] == true
    }
  end

  defp rule_attrs(%V1.PlacementRule{} = r) do
    %{
      "id" => r.rule_id,
      "title" => r.title,
      "builtin" => key_of(@builtins, r.builtin),
      "guild_id" => r.guild_id,
      "role_id" => r.role_id,
      "channel_id" => r.channel_id,
      "size_above" => r.size_above_bytes,
      "keep" => key_of(@keeps, r.keep),
      "keep_days" => r.keep_days,
      "healthy_people" => r.healthy_people,
      "outside_quota" => r.outside_quota
    }
  end

  defp key_of(map, value), do: Enum.find_value(map, fn {k, v} -> v == value && k end)

  def get_instance_info(%V1.GetInstanceInfoRequest{}, _context) do
    info = Instance.info()

    {:ok,
     %V1.GetInstanceInfoResponse{
       instance: Proto.instance_info(info),
       registration: Proto.registration(info.registration),
       login_providers:
         if(Enum.any?(Kitsulan.Identity.OAuth.providers(), & &1.login),
           do: [:LINKED_PROVIDER_OIDC],
           else: []
         ),
       limits: Proto.limits(info.limits),
       min_protocol_version: info.min_protocol_version,
       max_protocol_version: info.max_protocol_version,
       server_time_ms: info.server_time_ms,
       setup_required: info.setup_required,
       static_url: info.static_url,
       files_url: info.files_url,
       voice: info.voice,
       email_enabled: Kitsulan.Identity.Mailer.enabled?(),
       privacy_profile: Application.fetch_env!(:kitsulan, :privacy),
       connection_providers:
         Enum.map(
           Kitsulan.Identity.OAuth.providers(),
           &%V1.ConnectionProvider{id: &1.id, name: &1.name, login_enabled: &1.login}
         ),
       voice_nodes: Enum.map(info.voice_nodes, &struct(V1.VoiceNode, &1)),
       public_files: info.public_files,
       external_short_links: info.external_short_links,
       public_images: Proto.public_images([info.icon_blake3, info.background_blake3])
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
         admin: Proto.user(account.user, :own),
         session: Proto.session(account.session),
         recovery_codes: account.recovery_codes
       }}
    end
  end

  def create_instance_invite(%V1.CreateInstanceInviteRequest{} = request, context) do
    {:ok, code, invite} =
      Instance.create_invite({:rpc, context.user.id}, request.expires_in_s, request.max_uses)

    {:ok,
     %V1.CreateInstanceInviteResponse{
       code: code,
       expires_at_ms: Proto.to_ms(invite.expires_at),
       max_uses: invite.max_uses
     }}
  end

  def update_instance_settings(%V1.UpdateInstanceSettingsRequest{} = request, context) do
    attrs = %{
      name: request.instance_name,
      registration_mode: Proto.registration_mode(request.registration),
      max_saved_media: request.max_saved_media,
      max_bookmarks: request.max_bookmarks,
      change_log_days: request.change_log_days,
      description: request.description,
      icon_blake3: request.icon_blake3,
      background_blake3: request.background_blake3
    }

    with {:ok, settings} <- Instance.update_settings({:rpc, context.user.id}, attrs) do
      {:ok,
       %V1.UpdateInstanceSettingsResponse{
         instance: Proto.instance_info(Instance.info()),
         registration: Proto.registration(settings.registration_mode),
         max_saved_media: settings.max_saved_media,
         max_bookmarks: settings.max_bookmarks,
         change_log_days: settings.change_log_days
       }}
    end
  end
end
