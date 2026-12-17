defmodule KitsulanWeb.Rpc.SettingsService do
  @moduledoc "Вызовы `kitsulan.settings.v1.SettingsService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.settings.v1.SettingsService"

  alias Kitsulan.{Error, Settings}
  alias Kitsulan.Settings.V1, as: V1
  alias KitsulanWeb.Rpc.Proto

  rpc "SetNotificationSettings",
      V1.SetNotificationSettingsRequest,
      V1.SetNotificationSettingsResponse

  rpc "SetUserSettings", V1.SetUserSettingsRequest, V1.SetUserSettingsResponse

  def set_user_settings(%V1.SetUserSettingsRequest{} = r, ctx) do
    attrs = %{
      changes: Proto.user_settings_changes(r),
      preferences: r.client_preferences,
      preferences_version: r.client_preferences_version,
      issued_at_ms: r.issued_at_ms
    }

    case Settings.set_user_settings(ctx.user.id, attrs) do
      {:ok, result} ->
        {:ok,
         %V1.SetUserSettingsResponse{
           settings: Proto.user_settings(result.setting),
           applied: result.applied
         }}

      # Текущие настройки — в `details`: клиент сливает с ними свои и повторяет.
      {:conflict, current} ->
        {:error,
         Error.new(
           :conflict,
           "блок настроек клиента уже изменён: версия #{current.preferences_version}",
           reason: :version_changed,
           params: %{version: current.preferences_version},
           details: [Proto.user_settings(current)]
         )}

      {:error, _} = error ->
        error
    end
  end

  def set_notification_settings(%V1.SetNotificationSettingsRequest{} = r, ctx) do
    attrs = %{
      guild_id: r.guild_id,
      channel_id: r.channel_id,
      hide_new_posts: r.hide_new_posts,
      unread_badges:
        if(is_nil(r.unread_badges), do: :legacy, else: Proto.notification_level(r.unread_badges)),
      level: Proto.notification_level(r.level),
      muted: r.muted,
      muted_until_ms: r.muted_until_ms,
      suppress_everyone: r.suppress_everyone,
      suppress_roles: r.suppress_roles,
      hide_unread_badge: r.hide_unread_badge,
      hide_muted_channels: r.hide_muted_channels,
      collapsed: r.collapsed,
      issued_at_ms: r.issued_at_ms
    }

    with {:ok, result} <- Settings.set_notifications(ctx.user.id, attrs) do
      {:ok,
       %V1.SetNotificationSettingsResponse{
         settings: Proto.notification_settings(result.setting),
         applied: result.applied
       }}
    end
  end
end
