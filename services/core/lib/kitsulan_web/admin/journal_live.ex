# SPDX-License-Identifier: AGPL-3.0-or-later
# По образцу журнала панели администратора Fluxer (fluxer_admin, src/templates/pages/audit_logs.rs,
# © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.JournalLive do
  @moduledoc """
  «Журнал» панели администратора (Р298): журнал инстанса (Р149) страницами, новые первыми. Отбор по
  виду записи — в адресе (`?kind=`), чтобы отобранным можно было поделиться ссылкой.
  """

  use KitsulanWeb, :admin_live

  import KitsulanWeb.Admin.Text, only: [t: 1, t: 2, audit_kind: 1]

  alias Kitsulan.{Audit, Instance}
  alias KitsulanWeb.Admin.JournalComponent

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: t(:journal_title),
       kinds: Enum.sort_by(Audit.kinds(:instance), &audit_kind/1),
       days: Instance.settings().audit_log_days
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    kind = if params["kind"] in socket.assigns.kinds, do: params["kind"]
    {:noreply, assign(socket, :kind, kind)}
  end

  @impl true
  def handle_event("filter", %{"kind" => ""}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/admin/journal")}

  def handle_event("filter", %{"kind" => kind}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/admin/journal?#{%{kind: kind}}")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:journal} flash={@flash}>
      <.page_header title={t(:journal_title)} description={t(:journal_intro, days: @days)} />

      <form id="journal-filter" phx-change="filter" class="mb-4 max-w-md">
        <.form_field
          name="kind"
          type="select"
          label={t(:journal_kind)}
          value={@kind || ""}
          options={[{t(:journal_all), ""} | Enum.map(@kinds, &{audit_kind(&1), &1})]}
        />
      </form>

      <.live_component module={JournalComponent} id="journal" scope={:instance} kind={@kind} />
    </Layouts.app>
    """
  end
end
