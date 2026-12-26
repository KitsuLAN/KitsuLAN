# SPDX-License-Identifier: AGPL-3.0-or-later
# По образцу настроек инстанса панели администратора Fluxer (fluxer_admin,
# src/templates/pages/instance_config.rs, © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.SettingsLive do
  @moduledoc """
  «Настройки» панели администратора (Р298): сервер (имя, регистрация, срок журнала изменений —
  `Kitsulan.Instance.update_settings/2`), администрирование (сроки устройств и журнала, сброс доступа,
  обязательный код из приложения — `Kitsulan.Admin.set_setting/3`), жалобы (Р365: срок решённых,
  адрес правил для форм), потолки голоса и видео (Р323) и
  приглашения на инстанс: создать
  (код — один раз), список, отозвать. Визитка — в редакторе главной в клиенте. Каждое изменение —
  в журнал инстанса с пометкой «панель».
  """

  use KitsulanWeb, :admin_live

  alias Kitsulan.{Admin, Error, Instance}
  alias Kitsulan.Instance.Settings

  @admin_settings ~w(device_ttl_days audit_log_days admin_recovery admin_totp_required directory_applications_paused)
  # Жалобы (Р365): срок решённых и адрес правил для форм.
  @report_settings ~w(report_retention_days rules_url)
  # Голос и видео (Р323): в форме битрейты — кбит/с и Мбит/с, в настройках — бит/с.
  @voice_settings %{
    "max_voice_bitrate" => 1_000,
    "max_broadcasts" => 1,
    "max_broadcast_viewers" => 1,
    "max_voice_participants" => 1,
    "max_screen_share_height" => 1,
    "max_screen_share_fps" => 1,
    "max_screen_share_bitrate" => 1_000_000,
    "max_camera_height" => 1
  }
  @expires %{
    "hour" => 3_600,
    "day" => 86_400,
    "week" => 604_800,
    "month" => 2_592_000,
    "never" => 0
  }
  @max_uses 100_000

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: t(:settings_title), new_invite: nil) |> load()}
  end

  defp load(socket) do
    assign(socket,
      instance: Instance.settings(),
      admin_settings: Admin.settings(),
      invites: Instance.list_invites(),
      self_totp: Kitsulan.Identity.SecondFactor.enabled?(socket.assigns.admin.id)
    )
  end

  defp actor(socket), do: {:panel, socket.assigns.admin.id}

  @impl true
  def handle_event("save_instance", params, socket) do
    with {:ok, mode} <- registration_mode(params["registration"]),
         {:ok, media} <-
           integer(
             params["max_saved_media"] || to_string(socket.assigns.instance.max_saved_media),
             "max_saved_media"
           ),
         {:ok, bookmarks} <-
           integer(
             params["max_bookmarks"] || to_string(socket.assigns.instance.max_bookmarks),
             "max_bookmarks"
           ),
         {:ok, days} <- integer(params["change_log_days"], "change_log_days"),
         {:ok, _settings} <-
           Instance.update_settings(actor(socket), %{
             name: params["name"] || "",
             registration_mode: mode,
             allow_user_applications:
               Map.get(
                 params,
                 "allow_user_applications",
                 to_string(socket.assigns.instance.allow_user_applications)
               ) == "true",
             max_saved_media: media,
             max_bookmarks: bookmarks,
             change_log_days: days
           }) do
      {:noreply, socket |> put_flash(:info, t(:saved)) |> load()}
    else
      {:error, %Error{} = error} -> {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  def handle_event("save_admin", params, socket),
    do: save_settings(socket, @admin_settings, params, fn _name, raw -> raw end)

  def handle_event("save_reports", params, socket),
    do: save_settings(socket, @report_settings, params, fn _name, raw -> raw end)

  def handle_event("save_voice", params, socket) do
    save_settings(socket, Map.keys(@voice_settings), params, fn name, raw ->
      case Integer.parse(raw) do
        {value, ""} -> to_string(value * @voice_settings[name])
        _ -> raw
      end
    end)
  end

  def handle_event("create_invite", %{"expires" => expires, "max_uses" => max_uses}, socket) do
    create_invite(socket, expires, max_uses)
  end

  def handle_event("revoke_invite", %{"id" => id}, socket), do: revoke_invite(socket, id)

  # Изменённые поля формы — по одной настройке (`Admin.set_setting/3`): каждая в журнал.
  defp save_settings(socket, names, params, to_raw) do
    current = socket.assigns.admin_settings

    result =
      Enum.reduce_while(names, :ok, fn name, :ok ->
        raw = to_raw.(name, String.trim(to_string(params[name] || "")))

        if raw == to_string(current[name]) do
          {:cont, :ok}
        else
          case Admin.set_setting(actor(socket), name, raw) do
            {:ok, _value} -> {:cont, :ok}
            {:error, _} = error -> {:halt, error}
          end
        end
      end)

    case result do
      :ok ->
        {:noreply, socket |> put_flash(:info, t(:saved)) |> load()}

      {:error, %Error{} = error} ->
        {:noreply, socket |> put_flash(:error, error.message) |> load()}
    end
  end

  defp create_invite(socket, expires, max_uses) do
    with {:ok, seconds} <- Map.fetch(@expires, expires) |> known(),
         {:ok, uses} <- integer(max_uses, "max_uses"),
         true <-
           uses in 0..@max_uses || {:error, Error.invalid("max_uses", "от 0 до #{@max_uses}")} do
      {:ok, code, _invite} = Instance.create_invite(actor(socket), seconds, uses)
      link = KitsulanWeb.Endpoint.url() <> "/register?registration_url=" <> code

      {:noreply,
       socket
       |> assign(:new_invite, %{code: code, link: link})
       |> put_flash(:info, t(:invite_created))
       |> load()}
    else
      {:error, %Error{} = error} -> {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  defp revoke_invite(socket, id) do
    with {:ok, invite_id} <- integer(id, "id"),
         :ok <- Instance.revoke_invite(actor(socket), invite_id) do
      {:noreply, socket |> put_flash(:info, t(:invite_revoked_done)) |> load()}
    else
      {:error, %Error{} = error} -> {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  defp registration_mode(value) do
    case Enum.find(Settings.registration_modes(), &(Atom.to_string(&1) == value)) do
      nil -> {:error, Error.invalid("registration", "неизвестный режим регистрации")}
      mode -> {:ok, mode}
    end
  end

  defp integer(value, field) do
    case Integer.parse(to_string(value || "")) do
      {number, ""} -> {:ok, number}
      _ -> {:error, Error.invalid(field, "нужно целое число")}
    end
  end

  defp known({:ok, value}), do: {:ok, value}
  defp known(:error), do: {:error, Error.invalid("expires", "неизвестный срок")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:settings} flash={@flash}>
      <.page_header title={t(:settings_title)} description={t(:settings_intro)} />

      <div class="grid gap-4 lg:grid-cols-2">
        <.section_card id="instance-settings" title={t(:instance_title)}>
          <form id="instance-form" phx-submit="save_instance" class="flex flex-col gap-4">
            <.form_field
              name="name"
              label={t(:instance_name)}
              value={@instance.name}
              hint={t(:instance_name_hint)}
              maxlength="64"
              required
            />
            <.form_field
              name="registration"
              type="select"
              label={t(:registration)}
              value={@instance.registration_mode}
              hint={t(:registration_hint)}
              options={[
                {t(:registration_open_option), :open},
                {t(:registration_invite_option), :invite_only},
                {t(:registration_closed_option), :closed}
              ]}
            />
            <.form_field
              name="allow_user_applications"
              type="checkbox"
              label={t(:allow_user_applications)}
              value={@instance.allow_user_applications}
              hint={t(:allow_user_applications_hint)}
            />
            <.form_field
              name="max_saved_media"
              type="number"
              label={t(:max_saved_media)}
              value={@instance.max_saved_media}
              hint={t(:max_saved_media_hint)}
              min="1"
              max="10000"
            />
            <.form_field
              name="max_bookmarks"
              type="number"
              label={t(:max_bookmarks)}
              value={@instance.max_bookmarks}
              hint={t(:max_bookmarks_hint)}
              min="1"
              max="10000"
            />
            <.form_field
              name="change_log_days"
              type="number"
              label={t(:change_log_days)}
              value={@instance.change_log_days}
              hint={t(:change_log_days_hint)}
              min="1"
              max="365"
            />
            <div><.button type="submit" variant={:primary}>{t(:save)}</.button></div>
          </form>
          <div class="border-t border-neutral-200 pt-4">
            <h3 class="text-sm text-neutral-900">{t(:branding_title)}</h3>
            <p class="mt-1 text-sm text-neutral-500">{t(:branding_text)}</p>
          </div>
        </.section_card>

        <.section_card id="admin-settings" title={t(:admin_settings_title)}>
          <form id="admin-form" phx-submit="save_admin" class="flex flex-col gap-4">
            <.form_field
              name="device_ttl_days"
              type="number"
              label={t(:device_ttl_days)}
              value={@admin_settings["device_ttl_days"]}
              hint={t(:device_ttl_days_hint)}
              min="0"
              max="3650"
            />
            <.form_field
              name="audit_log_days"
              type="number"
              label={t(:audit_log_days)}
              value={@admin_settings["audit_log_days"]}
              hint={t(:audit_log_days_hint)}
              min="1"
              max="3650"
            />
            <.form_field
              name="directory_applications_paused"
              type="checkbox"
              label={t(:directory_applications_paused)}
              value={@admin_settings["directory_applications_paused"]}
              hint={t(:directory_applications_paused_hint)}
            />
            <.form_field
              name="admin_recovery"
              type="checkbox"
              label={t(:admin_recovery)}
              value={@admin_settings["admin_recovery"]}
              hint={t(:admin_recovery_hint)}
            />
            <.form_field
              name="admin_totp_required"
              type="checkbox"
              label={t(:admin_totp_required)}
              value={@admin_settings["admin_totp_required"]}
              hint={t(:admin_totp_required_hint)}
            />
            <p
              :if={!@self_totp and !@admin_settings["admin_totp_required"]}
              class="rounded-lg border border-yellow-200 bg-yellow-50 px-3 py-2 text-xs text-yellow-800"
            >
              {t(:admin_totp_self_warning)}
            </p>
            <div><.button type="submit" variant={:primary}>{t(:save)}</.button></div>
          </form>
        </.section_card>

        <.section_card id="report-settings" title={t(:report_settings_title)}>
          <form id="reports-form" phx-submit="save_reports" class="flex flex-col gap-4">
            <.form_field
              name="report_retention_days"
              type="number"
              label={t(:report_retention_days)}
              value={@admin_settings["report_retention_days"]}
              hint={t(:report_retention_days_hint)}
              min="1"
              max="3650"
            />
            <.form_field
              name="rules_url"
              type="url"
              label={t(:rules_url)}
              value={@admin_settings["rules_url"]}
              hint={t(:rules_url_hint)}
              maxlength="512"
            />
            <div><.button type="submit" variant={:primary}>{t(:save)}</.button></div>
          </form>
        </.section_card>

        <.section_card id="voice-settings" title={t(:voice_settings_title)} description={t(:voice_settings_intro)}>
          <form id="voice-form" phx-submit="save_voice" class="flex flex-col gap-4">
            <.form_field
              name="max_voice_bitrate"
              type="number"
              label={t(:max_voice_bitrate)}
              value={div(@admin_settings["max_voice_bitrate"], 1_000)}
              hint={t(:max_voice_bitrate_hint)}
              min="8"
              max="510"
            />
            <.form_field
              name="max_broadcasts"
              type="number"
              label={t(:max_broadcasts)}
              value={@admin_settings["max_broadcasts"]}
              hint={t(:max_broadcasts_hint)}
              min="0"
              max="100000"
            />
            <.form_field
              name="max_broadcast_viewers"
              type="number"
              label={t(:max_broadcast_viewers)}
              value={@admin_settings["max_broadcast_viewers"]}
              hint={t(:max_broadcast_viewers_hint)}
              min="0"
              max="100000"
            />
            <.form_field
              name="max_voice_participants"
              type="number"
              label={t(:max_voice_participants)}
              value={@admin_settings["max_voice_participants"]}
              hint={t(:max_voice_participants_hint)}
              min="0"
            />
            <.form_field
              name="max_screen_share_height"
              type="select"
              label={t(:max_screen_share_height)}
              value={@admin_settings["max_screen_share_height"]}
              options={for h <- [720, 1080, 1440, 2160], do: {"#{h}p", h}}
            />
            <.form_field
              name="max_screen_share_fps"
              type="select"
              label={t(:max_screen_share_fps)}
              value={@admin_settings["max_screen_share_fps"]}
              options={for f <- [15, 30, 60, 120], do: {"#{f}", f}}
            />
            <.form_field
              name="max_screen_share_bitrate"
              type="number"
              label={t(:max_screen_share_bitrate)}
              value={div(@admin_settings["max_screen_share_bitrate"], 1_000_000)}
              hint={t(:max_screen_share_bitrate_hint)}
              min="1"
              max="50"
            />
            <.form_field
              name="max_camera_height"
              type="select"
              label={t(:max_camera_height)}
              value={@admin_settings["max_camera_height"]}
              options={for h <- [480, 720, 1080], do: {"#{h}p", h}}
            />
            <div><.button type="submit" variant={:primary}>{t(:save)}</.button></div>
          </form>
        </.section_card>
      </div>

      <div class="mt-4">
        <.section_card id="invites" title={t(:invites_title)} description={t(:invites_intro)}>
          <form id="invite-form" phx-submit="create_invite" class="flex flex-col gap-3 sm:flex-row sm:items-end">
            <.form_field
              name="expires"
              type="select"
              label={t(:invite_expires)}
              value="week"
              options={[
                {t(:invite_expires_hour), "hour"},
                {t(:invite_expires_day), "day"},
                {t(:invite_expires_week), "week"},
                {t(:invite_expires_month), "month"},
                {t(:invite_expires_never), "never"}
              ]}
            />
            <.form_field name="max_uses" type="number" label={t(:invite_max_uses)} value="1" min="0" />
            <div><.button type="submit" variant={:primary}>{t(:invite_create)}</.button></div>
          </form>

          <dl
            :if={@new_invite}
            id="new-invite"
            class="flex flex-col gap-2 rounded-lg border border-green-200 bg-green-50 p-4"
          >
            <.data_field label={t(:invite_code)}>
              <span class="select-all font-mono">{@new_invite.code}</span>
            </.data_field>
            <.data_field label={t(:invite_link)}>
              <span class="select-all break-all font-mono text-xs">{@new_invite.link}</span>
            </.data_field>
          </dl>

          <p :if={@invites == []} class="text-sm text-neutral-500">{t(:invites_empty)}</p>

          <.table :if={@invites != []} id="invite-list" rows={@invites} row_id={&"invite-#{&1.invite.id}"}>
            <:col :let={view} label={t(:col_invite_created)} muted>
              {when_text(view.invite.inserted_at)}
            </:col>
            <:col :let={view} label={t(:col_invite_by)}>{view.created_by && "@" <> view.created_by}</:col>
            <:col :let={view} label={t(:col_invite_expires)} muted>
              {if view.invite.expires_at, do: when_text(view.invite.expires_at), else: t(:invite_no_expiry)}
            </:col>
            <:col :let={view} label={t(:col_invite_uses)}>
              {view.invite.uses} / {if view.invite.max_uses == 0,
                do: t(:invite_unlimited),
                else: view.invite.max_uses}
            </:col>
            <:col :let={view} label={t(:col_invite_status)}>
              <.badge variant={invite_variant(view.status)}>{invite_status(view.status)}</.badge>
            </:col>
            <:col :let={view}>
              <.button
                :if={view.status == :active}
                phx-click="revoke_invite"
                phx-value-id={view.invite.id}
                data-confirm={t(:invite_revoke_confirm)}
              >
                {t(:invite_revoke)}
              </.button>
            </:col>
          </.table>
        </.section_card>
      </div>
    </Layouts.app>
    """
  end

  defp invite_status(:active), do: t(:invite_active)
  defp invite_status(:expired), do: t(:invite_expired)
  defp invite_status(:used_up), do: t(:invite_used_up)
  defp invite_status(:revoked), do: t(:invite_revoked)

  defp invite_variant(:active), do: :success
  defp invite_variant(:revoked), do: :danger
  defp invite_variant(_), do: :default
end
