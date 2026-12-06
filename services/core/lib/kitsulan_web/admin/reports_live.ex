# SPDX-License-Identifier: AGPL-3.0-or-later
# По образцу очереди жалоб панели администратора Fluxer (fluxer_admin, src/templates/pages/reports.rs,
# © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.ReportsLive do
  @moduledoc """
  «Жалобы» панели администратора (Р365): очередь — срочные нерешённые первыми, потом остальные
  нерешённые, потом решённые. Отбор — состояние, на что жалоба, причина, только срочные; из карточки
  человека и сообщества — только их жалобы (`?user=`, `?guild=`). Отбор живёт в адресе страницы.
  """

  use KitsulanWeb, :admin_live

  import KitsulanWeb.Admin.Text, only: [t: 1, t: 2, report_reason: 1]

  alias Kitsulan.Reports.{Flows, Review}

  @page 50
  @params ~w(status target reason urgent user guild)

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: t(:reports_title), reasons: reason_options())}

  @impl true
  def handle_params(params, _uri, socket) do
    filter = filter(params)

    socket =
      socket
      |> assign(
        params: Map.take(params, @params),
        filter: filter,
        scope: scope(filter),
        reports: [],
        more: false
      )
      |> load()

    {:noreply, socket}
  end

  defp filter(params) do
    %{
      status: Map.get(%{"resolved" => :resolved, "all" => :all}, params["status"], :pending),
      target:
        Map.get(%{"message" => :message, "user" => :user, "guild" => :guild}, params["target"]),
      urgent: params["urgent"] == "true",
      reason: if(params["reason"] in Flows.reasons(), do: params["reason"]),
      user_id: id(params["user"]),
      guild_id: id(params["guild"])
    }
  end

  defp id(nil), do: nil

  defp id(raw) do
    case Integer.parse(raw) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  defp scope(%{user_id: id}) when is_integer(id) do
    name = with %{} = user <- Review.user(id), do: display_name(user)
    t(:reports_scope_user, name: name || id)
  end

  defp scope(%{guild_id: id}) when is_integer(id),
    do: t(:reports_scope_guild, name: Review.guild_name(id) || id)

  defp scope(_filter), do: nil

  defp load(socket) do
    loaded = socket.assigns.reports
    found = Review.list(socket.assigns.filter, length(loaded), @page + 1)
    assign(socket, reports: loaded ++ Enum.take(found, @page), more: length(found) > @page)
  end

  defp reason_options do
    [{t(:reports_reason_all), ""}] ++
      (Flows.reasons()
       |> Enum.map(&{report_reason(&1), &1})
       |> Enum.sort())
  end

  @impl true
  def handle_event("filter", params, socket) do
    query =
      socket.assigns.params
      |> Map.take(~w(user guild))
      |> Map.merge(Map.take(params, ~w(status target reason urgent)))
      |> Enum.reject(fn {_key, value} -> value in ["", "false", nil] end)

    {:noreply, push_patch(socket, to: ~p"/admin/reports?#{query}")}
  end

  def handle_event("more", _params, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:reports} flash={@flash}>
      <.page_header title={t(:reports_title)} description={t(:reports_intro)} />

      <.section_card id="reports">
        <form id="reports-filter" phx-change="filter" phx-submit="filter" class="mb-4 grid gap-3 md:grid-cols-4">
          <.form_field
            name="status"
            type="select"
            label={t(:reports_status)}
            value={@params["status"] || "pending"}
            options={[
              {t(:reports_status_pending), "pending"},
              {t(:reports_status_resolved), "resolved"},
              {t(:reports_status_all), "all"}
            ]}
          />
          <.form_field
            name="target"
            type="select"
            label={t(:reports_target)}
            value={@params["target"] || ""}
            options={[
              {t(:reports_target_all), ""},
              {t(:target_message), "message"},
              {t(:target_user), "user"},
              {t(:target_guild), "guild"}
            ]}
          />
          <.form_field
            name="reason"
            type="select"
            label={t(:reports_reason)}
            value={@params["reason"] || ""}
            options={@reasons}
          />
          <div class="flex items-end pb-2">
            <.form_field
              name="urgent"
              type="checkbox"
              label={t(:reports_urgent_only)}
              value={@params["urgent"] == "true"}
            />
          </div>
        </form>

        <p :if={@scope} class="mb-4 flex flex-wrap items-center gap-2 text-sm text-neutral-700">
          <span>{@scope}</span>
          <.link patch={~p"/admin/reports"} class="text-neutral-900 underline">{t(:reports_scope_clear)}</.link>
        </p>

        <p :if={@reports == []} class="py-8 text-center text-sm text-neutral-500">{t(:reports_none)}</p>

        <.table :if={@reports != []} id="report-rows" rows={@reports} row_id={&"report-#{&1.report.id}"}>
          <:col :let={row} label={t(:col_report)}>
            <div class="flex flex-col items-start gap-1">
              <div class="flex flex-wrap gap-1">
                <.badge :if={row.report.urgent} variant={:danger}>{t(:report_urgent)}</.badge>
                <.badge>{target_label(row.report.target)}</.badge>
              </div>
              <.link navigate={~p"/admin/reports/#{row.report.id}"} class="font-medium hover:underline">
                {report_reason(row.report.reason)}
              </.link>
              <span class="text-xs text-neutral-500">{when_text(row.report.inserted_at)}</span>
            </div>
          </:col>
          <:col :let={row} label={t(:col_report_target)}>
            <.target_cell row={row} />
          </:col>
          <:col :let={row} label={t(:col_report_from)}>
            <.person_link :if={row.reporter} user={row.reporter} />
            <span :if={is_nil(row.reporter)} class="text-sm text-neutral-500">
              {t(:report_no_account, id: row.report.reporter_id)}
            </span>
          </:col>
          <:col :let={row} label={t(:col_report_state)}>
            <.report_state report={row.report} />
          </:col>
        </.table>

        <div :if={@more} class="mt-4">
          <.button phx-click="more">{t(:more)}</.button>
        </div>
      </.section_card>
    </Layouts.app>
    """
  end

  attr :row, :map, required: true

  defp target_cell(%{row: %{report: %{target: :message}}} = assigns) do
    ~H"""
    <div class="flex min-w-48 flex-col gap-1">
      <p class="line-clamp-3 whitespace-pre-wrap text-sm wrap-anywhere">{@row.snippet}</p>
      <.person_link :if={@row.reported} user={@row.reported} />
      <span :if={@row.guild_name} class="text-xs text-neutral-500">{@row.guild_name}</span>
    </div>
    """
  end

  defp target_cell(%{row: %{report: %{target: :user}}} = assigns) do
    ~H"""
    <div class="flex flex-col gap-1">
      <.person_link :if={@row.reported} user={@row.reported} />
      <span :if={is_nil(@row.reported)} class="text-sm">{@row.profile_name || @row.report.reported_user_id}</span>
      <span :if={@row.guild_name} class="text-xs text-neutral-500">{@row.guild_name}</span>
    </div>
    """
  end

  defp target_cell(assigns) do
    ~H"""
    <.link navigate={~p"/admin/guilds/#{@row.report.guild_id}"} class="text-sm font-medium hover:underline">
      {@row.guild_name || @row.report.guild_id}
    </.link>
    """
  end

  defp target_label(:message), do: t(:target_message)
  defp target_label(:user), do: t(:target_user)
  defp target_label(:guild), do: t(:target_guild)
end
