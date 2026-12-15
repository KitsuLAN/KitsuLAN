# SPDX-License-Identifier: AGPL-3.0-or-later
# По образцу карточки пользователя панели администратора Fluxer (fluxer_admin,
# src/templates/pages/user_detail_tabs, © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.PersonLive do
  @moduledoc """
  Карточка человека в панели администратора (Р298): учётная запись, действующие устройства,
  сообщества, последние жалобы на него (Р365) и действия — отключить и включить (Р125), закрыть сессии. Выдать и снять администратора
  и сбросить доступ панель не делает — только `kitsulan-admin` на сервере: здесь готовые команды.
  Каждое действие — в журнал инстанса с пометкой «панель».
  """

  use KitsulanWeb, :admin_live

  alias Kitsulan.{Admin, Error}
  alias Kitsulan.Reports.Review

  # Последних жалоб на человека в карточке (Р365).
  @reports 5

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Integer.parse(id) do
      {user_id, ""} -> {:ok, load(socket, user_id)}
      _ -> {:ok, assign(socket, person: nil, page_title: t(:person_not_found))}
    end
  end

  defp load(socket, user_id) do
    case Admin.person(user_id) do
      {:ok, person} ->
        assign(socket,
          user_id: user_id,
          person: person,
          badges: Kitsulan.InstanceBadges.list(),
          grants: Kitsulan.InstanceBadges.assignments(user_id),
          page_title: display_name(person.view.user),
          reports: Review.list(%{status: :all, user_id: user_id}, 0, @reports)
        )

      {:error, _} ->
        assign(socket, user_id: user_id, person: nil, page_title: t(:person_not_found))
    end
  end

  defp actor(socket), do: {:panel, socket.assigns.admin.id}

  @impl true
  def handle_event(action, %{"id" => value}, socket) when action in ["grant", "revoke"] do
    id = KitsulanWeb.Admin.BadgesLive.parse_id(value)

    with true <- is_integer(id),
         {:ok, _} = result <-
           Kitsulan.InstanceBadges.grant(
             actor(socket),
             id,
             socket.assigns.user_id,
             action == "grant"
           ) do
      {:noreply, done(socket, result, t(:badge_saved))}
    else
      _ -> {:noreply, put_flash(socket, :error, t(:badge_missing))}
    end
  end

  def handle_event("deactivate", %{"reason" => reason}, socket) do
    result = Admin.deactivate(actor(socket), socket.assigns.user_id, String.slice(reason, 0, 500))
    {:noreply, done(socket, result, t(:deactivated))}
  end

  def handle_event("reactivate", %{"reason" => reason}, socket) do
    result = Admin.reactivate(actor(socket), socket.assigns.user_id, String.slice(reason, 0, 500))
    {:noreply, done(socket, result, t(:reactivated))}
  end

  def handle_event("close_sessions", _params, socket) do
    case Admin.close_sessions(actor(socket), socket.assigns.user_id) do
      {:ok, count} -> {:noreply, done(socket, {:ok, count}, t(:sessions_closed, count: count))}
      error -> {:noreply, done(socket, error, nil)}
    end
  end

  defp done(socket, {:ok, _}, message),
    do: socket |> put_flash(:info, message) |> load(socket.assigns.user_id)

  defp done(socket, {:error, %Error{} = error}, _message),
    do: put_flash(socket, :error, error.message)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:people} flash={@flash}>
      <.link
        navigate={~p"/admin/people"}
        class="mb-2 inline-flex items-center gap-1 rounded text-sm text-neutral-600 hover:text-neutral-900"
      >
        <span aria-hidden="true">←</span> {t(:back_to_people)}
      </.link>

      <p :if={is_nil(@person)} class="py-16 text-center text-sm text-neutral-500">
        {t(:person_not_found)}
      </p>

      <%= if @person do %>
        <% view = @person.view %>
        <% user = view.user %>
        <% self? = user.id == @admin.id %>
        <.page_header title={display_name(user)} description={"@" <> user.username}>
          <:actions><.person_marks view={view} self_id={@admin.id} /></:actions>
        </.page_header>

        <div class="grid gap-4 lg:grid-cols-2">
          <.section_card id="account" title={t(:account_title)}>
            <dl class="flex flex-col gap-2">
              <.data_field label={t(:user_id)}><span class="font-mono">{user.id}</span></.data_field>
              <.data_field label={t(:account_state)}>{state(user, view)}</.data_field>
              <.data_field label={t(:created)}>{when_text(view.created_at)}</.data_field>
              <.data_field label={t(:last_seen)}>{when_text(view.last_seen_at)}</.data_field>
              <.data_field label={t(:server_admin)}>{if view.admin, do: t(:yes), else: t(:no)}</.data_field>
              <.data_field label={t(:totp)}>{if view.totp, do: t(:yes), else: t(:no)}</.data_field>
            </dl>
          </.section_card>

          <.section_card id="actions" title={t(:actions_title)} description={t(:actions_intro)}>
            <form
              :if={!self? and is_nil(view.deactivated_at)}
              id="deactivate-form"
              phx-submit="deactivate"
              class="flex flex-col gap-2"
            >
              <.reason_field />
              <p class="text-xs text-neutral-500">{t(:deactivate_hint)}</p>
              <div>
                <.button type="submit" variant={:danger} data-confirm={t(:deactivate_confirm)}>
                  {t(:deactivate)}
                </.button>
              </div>
            </form>

            <form :if={view.deactivated_at} id="reactivate-form" phx-submit="reactivate" class="flex flex-col gap-2">
              <.reason_field />
              <div><.button type="submit" variant={:primary}>{t(:reactivate)}</.button></div>
            </form>

            <div :if={is_nil(view.deactivated_at)} class="border-t border-neutral-200 pt-4">
              <.button
                id="close-sessions"
                phx-click="close_sessions"
                data-confirm={if self?, do: t(:close_sessions_self_confirm), else: t(:close_sessions_confirm)}
              >
                {t(:close_sessions)}
              </.button>
            </div>
          </.section_card>
        </div>

        <div class="mt-4 grid gap-4 lg:grid-cols-2">
          <.section_card id="devices" title={t(:devices_title)} description={t(:devices_intro)}>
            <p :if={@person.devices == []} class="text-sm text-neutral-500">{t(:devices_empty)}</p>
            <ul :if={@person.devices != []} class="flex flex-col divide-y divide-neutral-200">
              <li :for={device <- @person.devices} class="flex flex-col gap-0.5 py-2 text-sm">
                <span class="text-neutral-900">{device_name(device)}</span>
                <span class="text-xs text-neutral-500">
                  {device_kind(device.client_kind)}{if device.client_version != "",
                    do: " " <> device.client_version} · {when_text(device.last_seen_at)}
                </span>
              </li>
            </ul>
          </.section_card>

          <.section_card id="guilds" title={t(:guilds_title)}>
            <p :if={@person.guilds == []} class="text-sm text-neutral-500">{t(:guilds_empty)}</p>
            <ul :if={@person.guilds != []} class="flex flex-col divide-y divide-neutral-200">
              <li :for={guild <- @person.guilds} class="flex flex-wrap items-center gap-2 py-2 text-sm">
                <.link navigate={~p"/admin/guilds/#{guild.id}"} class="text-neutral-900 hover:underline">
                  {guild.name}
                </.link>
                <.badge :if={guild.owner}>{t(:guild_owner)}</.badge>
                <span class="text-xs text-neutral-500">{t(:joined, date: when_text(guild.joined_at))}</span>
              </li>
            </ul>
          </.section_card>
        </div>

        <div class="mt-4">
          <.section_card id="person-badges" title={t(:nav_badges)}>
            <:actions><.link navigate={~p"/admin/badges"} class="text-sm hover:underline">{t(:badge_manage)}</.link></:actions>
            <p :if={@badges == []} class="text-sm text-neutral-500">{t(:badge_empty)}</p>
            <div :for={badge <- @badges} id={"person-badge-#{badge.id}"} class="flex flex-wrap gap-3 items-center py-2 text-sm">
              <img src={~p"/instance-badges/#{badge.image_key}"} alt="" class="h-8 w-8 object-contain" />
              <span class="flex-1">{badge.name}</span>
              <.badge :if={MapSet.member?(@grants.automatic,badge.id)} variant={:info}>{t(:badge_auto)}</.badge>
              <%= if MapSet.member?(@grants.manual,badge.id) do %>
                <.button phx-click="revoke" phx-value-id={badge.id}>{t(:badge_revoke)}</.button>
              <% else %>
                <.button phx-click="grant" phx-value-id={badge.id}>{t(:badge_grant)}</.button>
              <% end %>
            </div>
          </.section_card>
        </div>

        <div class="mt-4">
          <.section_card id="person-reports" title={t(:person_reports_title)}>
            <.reports_brief reports={@reports} all={~p"/admin/reports?#{[status: "all", user: @user_id]}"} />
          </.section_card>
        </div>

        <div class="mt-4">
          <.section_card id="cli" title={t(:cli_title)} description={t(:cli_intro)}>
            <dl class="flex flex-col gap-3">
              <.data_field :if={!view.admin} label={t(:cli_grant)}>
                <.command>kitsulan-admin admin grant {user.username}</.command>
              </.data_field>
              <.data_field :if={view.admin and !self?} label={t(:cli_revoke)}>
                <.command>kitsulan-admin admin revoke {user.username}</.command>
              </.data_field>
              <.data_field label={t(:cli_reset)}>
                <.command>kitsulan-admin reset-access {user.username}</.command>
              </.data_field>
            </dl>
          </.section_card>
        </div>
      <% end %>
    </Layouts.app>
    """
  end

  defp reason_field(assigns) do
    ~H"""
    <label class="flex flex-col gap-1.5 text-sm text-neutral-700">
      {t(:reason)}
      <textarea
        name="reason"
        maxlength="500"
        rows="2"
        class="rounded-lg border border-neutral-300 px-3 py-2 text-sm text-neutral-900 focus:border-neutral-500 focus:outline-none focus:ring-2 focus:ring-neutral-300"
      ></textarea>
    </label>
    """
  end

  slot :inner_block, required: true

  defp command(assigns) do
    ~H"""
    <code class="block overflow-x-auto whitespace-nowrap rounded bg-neutral-100 px-2 py-1 font-mono text-xs text-neutral-800">
      docker compose -f deploy/compose.yaml exec core {render_slot(@inner_block)}
    </code>
    """
  end

  defp state(user, view) do
    cond do
      user.deleted_at -> t(:state_deleted)
      user.deletion_at -> t(:state_deleting, date: when_text(user.deletion_at))
      view.deactivated_at -> t(:state_disabled, date: when_text(view.deactivated_at))
      true -> t(:state_active)
    end
  end

  defp device_name(%{name: ""}), do: t(:kind_unspecified)
  defp device_name(%{name: name}), do: name

  defp device_kind(:desktop), do: t(:kind_desktop)
  defp device_kind(:web), do: t(:kind_web)
  defp device_kind(:mobile), do: t(:kind_mobile)
  defp device_kind(:bot), do: t(:kind_bot)
  defp device_kind(_), do: t(:kind_unspecified)
end
