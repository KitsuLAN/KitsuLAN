# SPDX-License-Identifier: AGPL-3.0-or-later
# По образцу списка людей панели администратора Fluxer (fluxer_admin, src/templates/pages/users_list.rs,
# © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.PeopleLive do
  @moduledoc """
  «Люди» панели администратора (Р298): люди сервера по началу имени, страницами по id
  (`Kitsulan.Admin.list_users/3`); пометки — администратор, отключён, удаляется, код из приложения.
  """

  use KitsulanWeb, :admin_live

  alias Kitsulan.Admin

  @page 50

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, t(:people_title)) |> search("")}
  end

  defp search(socket, query) do
    found = Admin.list_users(query, @page + 1, 0)
    assign(socket, query: query, people: Enum.take(found, @page), more: length(found) > @page)
  end

  @impl true
  def handle_event("search", %{"query" => query}, socket),
    do: {:noreply, search(socket, String.slice(query, 0, 64))}

  def handle_event("more", _params, socket) do
    after_id = List.last(socket.assigns.people).user.id
    found = Admin.list_users(socket.assigns.query, @page + 1, after_id)

    {:noreply,
     assign(socket,
       people: socket.assigns.people ++ Enum.take(found, @page),
       more: length(found) > @page
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:people} flash={@flash}>
      <.page_header title={t(:people_title)} description={t(:people_intro)} />

      <form id="people-search" phx-change="search" phx-submit="search" class="mb-4 max-w-md">
        <label class="flex flex-col gap-1.5 text-sm text-neutral-700">
          {t(:people_search)}
          <input
            type="search"
            name="query"
            value={@query}
            maxlength="64"
            phx-debounce="300"
            autocomplete="off"
            class="rounded-lg border border-neutral-300 bg-white px-3 py-2 text-base text-neutral-900 focus:border-neutral-500 focus:outline-none focus:ring-2 focus:ring-neutral-300"
          />
        </label>
      </form>

      <p :if={@people == []} class="py-12 text-center text-sm text-neutral-500">{t(:people_empty)}</p>

      <.table :if={@people != []} id="people" rows={@people} row_id={&"person-#{&1.user.id}"}>
        <:col :let={person} label={t(:col_person)}><.person_link user={person.user} /></:col>
        <:col :let={person} label={t(:col_marks)}>
          <.person_marks view={person} self_id={@admin.id} />
        </:col>
        <:col :let={person} label={t(:col_devices)}>{person.devices}</:col>
        <:col :let={person} label={t(:col_last_seen)} muted>{when_text(person.last_seen_at)}</:col>
        <:col :let={person} label={t(:col_created)} muted>{when_text(person.created_at)}</:col>
      </.table>

      <div :if={@more} class="mt-4">
        <.button phx-click="more">{t(:more)}</.button>
      </div>
    </Layouts.app>
    """
  end
end
