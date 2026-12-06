# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.Admin.LinksLive do
  @moduledoc """
  «Короткие ссылки» панели администратора (Р340): выключатель ссылок на чужие сайты
  (`external_short_links`, по умолчанию выключен), сколько живых ссылок, поиск по цели или коду и
  удаление — одной ссылки или всех ссылок человека, с записью в журнал инстанса
  (`Kitsulan.ShortLinks.admin_delete/2`, `admin_delete_all/2`). Жалоб на ссылки нет (жалобы Р365 — на
  сообщения, людей и сообщества): плохую ссылку администратор находит поиском по сайту.
  """

  use KitsulanWeb, :admin_live

  alias Kitsulan.{Admin, Error, ShortLinks}

  @page 100

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: t(:links_title), query: "") |> assign_links()}
  end

  defp assign_links(socket) do
    assign(socket,
      settings: Admin.settings(),
      counts: ShortLinks.counts(),
      links: ShortLinks.admin_list(query: socket.assigns.query, limit: @page)
    )
  end

  defp actor(socket), do: {:panel, socket.assigns.admin.id}

  @impl true
  def handle_event("search", %{"query" => query}, socket),
    do: {:noreply, socket |> assign(query: String.slice(query, 0, 200)) |> assign_links()}

  def handle_event("save_links", params, socket) do
    value = if params["external_short_links"] == "true", do: "true", else: "false"

    result =
      if value == to_string(socket.assigns.settings["external_short_links"]),
        do: {:ok, :unchanged},
        else: Admin.set_setting(actor(socket), "external_short_links", value)

    case result do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, t(:saved)) |> assign_links()}
      {:error, %Error{} = error} -> {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  def handle_event("delete", %{"code" => code}, socket) do
    case ShortLinks.admin_delete(actor(socket), code) do
      :ok ->
        {:noreply, socket |> put_flash(:info, t(:link_deleted)) |> assign_links()}

      {:error, %Error{} = error} ->
        {:noreply, socket |> put_flash(:error, error.message) |> assign_links()}
    end
  end

  def handle_event("delete_all", %{"author" => author}, socket) do
    {:ok, count} = ShortLinks.admin_delete_all(actor(socket), String.to_integer(author))
    {:noreply, socket |> put_flash(:info, t(:links_deleted, count: count)) |> assign_links()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:links} flash={@flash}>
      <.page_header title={t(:links_title)} description={t(:links_intro)} />

      <.section_card id="link-settings" title={t(:links_settings_title)} description={t(:links_settings_intro)}>
        <form id="links-settings" phx-submit="save_links" class="flex flex-col gap-4">
          <.form_field
            name="external_short_links"
            type="checkbox"
            label={t(:external_short_links)}
            value={@settings["external_short_links"]}
            hint={t(:external_short_links_hint)}
          />
          <div><.button type="submit" variant={:primary}>{t(:save)}</.button></div>
        </form>
      </.section_card>

      <div class="mt-4">
        <.section_card
          id="links"
          title={t(:links_list_title)}
          description={t(:links_counts, total: @counts.total, external: @counts.external)}
        >
          <form id="links-search" phx-change="search" phx-submit="search" class="mb-4 max-w-md">
            <label class="flex flex-col gap-1.5 text-sm text-neutral-700">
              {t(:links_search)}
              <input
                type="search"
                name="query"
                value={@query}
                maxlength="200"
                phx-debounce="300"
                autocomplete="off"
                class="rounded-lg border border-neutral-300 bg-white px-3 py-2 text-base text-neutral-900 focus:border-neutral-500 focus:outline-none focus:ring-2 focus:ring-neutral-300"
              />
            </label>
          </form>

          <p :if={@links == []} class="py-8 text-center text-sm text-neutral-500">{t(:links_none)}</p>

          <.table :if={@links != []} id="short-links" rows={@links} row_id={&"link-#{&1.code}"}>
            <:col :let={link} label={t(:col_link)}>
              <span class="font-mono">/s/{link.code}</span>
            </:col>
            <:col :let={link} label={t(:col_link_target)}>
              <div class="flex flex-col gap-1">
                <div :if={link.external} class="flex flex-wrap items-center gap-1">
                  <.badge variant={:warning}>{t(:link_external)}</.badge>
                  <span class="font-medium wrap-anywhere">{ShortLinks.site(link)}</span>
                </div>
                <span class="font-mono text-xs text-neutral-600 wrap-anywhere">{link.target}</span>
              </div>
            </:col>
            <:col :let={link} label={t(:col_link_author)}>
              <.person_link
                :if={link.username}
                user={%{id: link.author_id, username: link.username, display_name: link.display_name}}
              />
            </:col>
            <:col :let={link} label={t(:col_link_created)}>
              <span class="text-sm">{when_text(link.inserted_at)}</span>
              <span :if={link.expires_at} class="block text-xs text-neutral-500">
                {t(:link_until, until: when_text(link.expires_at))}
              </span>
            </:col>
            <:col :let={link} label="">
              <div class="flex flex-wrap gap-2">
                <.button
                  variant={:danger}
                  phx-click="delete"
                  phx-value-code={link.code}
                  data-confirm={t(:link_delete_confirm)}
                >
                  {t(:link_delete)}
                </.button>
                <.button
                  phx-click="delete_all"
                  phx-value-author={link.author_id}
                  data-confirm={t(:links_delete_all_confirm)}
                >
                  {t(:links_delete_all)}
                </.button>
              </div>
            </:col>
          </.table>
        </.section_card>
      </div>
    </Layouts.app>
    """
  end
end
