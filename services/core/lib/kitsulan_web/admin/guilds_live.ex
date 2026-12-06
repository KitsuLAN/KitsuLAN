# SPDX-License-Identifier: AGPL-3.0-or-later
# По образцу списка сообществ панели администратора Fluxer (fluxer_admin,
# src/templates/pages/guilds_list.rs, © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.GuildsLive do
  @moduledoc """
  «Сообщества» панели администратора (Р298): сообщества сервера по началу имени или по id, страницами
  по id (`Kitsulan.Admin.list_guilds/3`). Только просмотр.
  """

  use KitsulanWeb, :admin_live

  alias Kitsulan.Admin

  @page 50

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, t(:guilds_title)) |> search("")}
  end

  defp search(socket, query) do
    found = Admin.list_guilds(query, @page + 1, 0)
    assign(socket, query: query, guilds: Enum.take(found, @page), more: length(found) > @page)
  end

  @impl true
  def handle_event("search", %{"query" => query}, socket),
    do: {:noreply, search(socket, String.slice(query, 0, 64))}

  def handle_event("more", _params, socket) do
    after_id = List.last(socket.assigns.guilds).guild.id
    found = Admin.list_guilds(socket.assigns.query, @page + 1, after_id)

    {:noreply,
     assign(socket,
       guilds: socket.assigns.guilds ++ Enum.take(found, @page),
       more: length(found) > @page
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:guilds} flash={@flash}>
      <.page_header title={t(:guilds_title)} description={t(:guilds_intro)} />

      <form id="guilds-search" phx-change="search" phx-submit="search" class="mb-4 max-w-md">
        <label class="flex flex-col gap-1.5 text-sm text-neutral-700">
          {t(:guilds_search)}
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

      <p :if={@guilds == []} class="py-12 text-center text-sm text-neutral-500">{t(:guilds_none)}</p>

      <.table :if={@guilds != []} id="guilds" rows={@guilds} row_id={&"guild-#{&1.guild.id}"}>
        <:col :let={view} label={t(:col_guild)}>
          <.link
            navigate={~p"/admin/guilds/#{view.guild.id}"}
            class="flex flex-col rounded hover:underline focus:outline-none focus-visible:ring-2 focus-visible:ring-neutral-400"
          >
            <span class="font-medium">{view.guild.name}</span>
            <span class="font-mono text-xs text-neutral-500">{view.guild.id}</span>
          </.link>
        </:col>
        <:col :let={view} label={t(:col_marks)}>
          <.badge :if={view.guild.deleted_at} variant={:danger}>{t(:mark_guild_deleted)}</.badge>
        </:col>
        <:col :let={view} label={t(:col_owner)}>
          <.person_link :if={view.owner} user={view.owner} />
        </:col>
        <:col :let={view} label={t(:col_members)}>{view.members}</:col>
        <:col :let={view} label={t(:col_channels)}>{view.channels}</:col>
        <:col :let={view} label={t(:col_created)} muted>{when_text(view.guild.inserted_at)}</:col>
      </.table>

      <div :if={@more} class="mt-4">
        <.button phx-click="more">{t(:more)}</.button>
      </div>
    </Layouts.app>
    """
  end
end
