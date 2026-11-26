defmodule KitsulanWeb.Rpc.SettingsService do
  @moduledoc "Вызовы `kitsulan.settings.v1.SettingsService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.settings.v1.SettingsService"

  alias Kitsulan.Settings
  alias Kitsulan.Settings.V1, as: V1
  alias KitsulanWeb.Rpc.Proto

  rpc "SetNotificationSettings",
      V1.SetNotificationSettingsRequest,
      V1.SetNotificationSettingsResponse

  def set_notification_settings(%V1.SetNotificationSettingsRequest{} = r, ctx) do
    attrs = %{
      guild_id: r.guild_id,
      channel_id: r.channel_id,
      level: Proto.notification_level(r.level),
      muted: r.muted,
      muted_until_ms: r.muted_until_ms,
      suppress_everyone: r.suppress_everyone,
      suppress_roles: r.suppress_roles,
      hide_unread_badge: r.hide_unread_badge,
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
