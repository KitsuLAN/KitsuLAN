# SPDX-License-Identifier: AGPL-3.0-or-later
# Вёрстка — по образцу панели администратора Fluxer (fluxer_admin, src/templates/layout*.rs,
# © Fluxer Platform AB, AGPL-3.0-or-later): классы Tailwind перенесены, разметка переписана на HEEx.
defmodule KitsulanWeb.Admin.Layouts do
  @moduledoc """
  Раскладка панели администратора (Р298): корневая страница (стили, скрипты, токен от подделки
  запросов) и рабочая — боковое меню, шапка с администратором и выходом, содержимое.
  """

  use Phoenix.Component

  import KitsulanWeb.Admin.Components
  import KitsulanWeb.Admin.Text, only: [t: 1, t: 2]

  alias Phoenix.LiveView.JS

  # Разделы меню: заголовок → пункты `{ключ, подпись, путь}`. Следующие части панели добавят свои.
  @nav [
    {:nav_server,
     [
       {:overview, :nav_overview, "/admin"},
       {:reports, :nav_reports, "/admin/reports"},
       {:people, :nav_people, "/admin/people"},
       {:badges, :nav_badges, "/admin/badges"},
       {:guilds, :nav_guilds, "/admin/guilds"},
       {:files, :nav_files, "/admin/files"},
       {:voice, :nav_voice, "/admin/voice"},
       {:cluster, :nav_cluster, "/admin/cluster"},
       {:links, :nav_links, "/admin/links"},
       {:journal, :nav_journal, "/admin/journal"},
       {:settings, :nav_settings, "/admin/settings"}
     ]}
  ]

  attr :inner_content, :any, required: true
  attr :page_title, :string, default: nil

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="ru">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Phoenix.Controller.get_csrf_token()} />
        <meta name="robots" content="noindex" />
        <title>{if @page_title, do: "#{@page_title} · #{t(:title)}", else: t(:title)} · KitsuLAN</title>
        <link rel="stylesheet" href="/admin/assets/app.css" />
        <script defer src="/admin/assets/phoenix.min.js">
        </script>
        <script defer src="/admin/assets/phoenix_live_view.min.js">
        </script>
        <script defer src="/admin/assets/app.js">
        </script>
      </head>
      <body class="min-h-screen bg-neutral-50 text-neutral-900">
        {@inner_content}
      </body>
    </html>
    """
  end

  attr :admin, :map, required: true
  attr :active, :atom, required: true
  attr :flash, :map, default: %{}

  # Нерешённые жалобы (Р365) — число у пункта меню; считает `KitsulanWeb.Admin.Auth`.
  attr :pending_reports, :integer, default: 0
  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, :nav, @nav)

    ~H"""
    <a href="#main-content" class="skip-link">{t(:skip_to_content)}</a>
    <div class="flex h-[100dvh]">
      <aside
        id="admin-sidebar"
        data-sidebar
        class="fixed inset-y-0 left-0 z-40 flex h-[100dvh] w-72 max-w-[85vw] -translate-x-full transform flex-col bg-neutral-900 text-white shadow-2xl transition-transform duration-200 ease-in-out lg:static lg:inset-auto lg:w-64 lg:max-w-none lg:translate-x-0 lg:shadow-none"
        aria-label={t(:title)}
      >
        <div class="flex items-center justify-between gap-3 border-b border-neutral-800 px-5 py-4 lg:px-6 lg:py-6">
          <a href="/admin" class="rounded focus:outline-none focus-visible:ring-2 focus-visible:ring-white/70">
            <span class="block font-bold text-kitsu-light">KitsuLAN</span>
            <span class="font-semibold text-base">{t(:title)}</span>
          </a>
          <button
            type="button"
            phx-click={close_menu()}
            class="inline-flex h-11 w-11 items-center justify-center rounded-md text-neutral-200 hover:bg-neutral-800 lg:hidden"
            aria-label={t(:close_menu)}
          >
            ✕
          </button>
        </div>
        <nav class="flex-1 space-y-4 overflow-y-auto p-4">
          <div :for={{section, items} <- @nav}>
            <div class="mb-2 text-xs uppercase text-neutral-400">{t(section)}</div>
            <div class="space-y-1">
              <.link
                :for={{key, label, path} <- items}
                navigate={path}
                aria-current={key == @active && "page"}
                class={[
                  "flex min-h-[44px] items-center justify-between gap-3 rounded px-3 py-2.5 text-sm transition-colors",
                  if(key == @active,
                    do: "bg-neutral-800 text-white",
                    else: "text-neutral-300 hover:bg-neutral-800 hover:text-white"
                  )
                ]}
              >
                <span>{t(label)}</span>
                <span
                  :if={key == :reports and @pending_reports > 0}
                  class="rounded-full bg-red-600 px-2 py-0.5 text-xs font-medium text-white"
                  aria-label={t(:reports_pending_count, count: @pending_reports)}
                >
                  {@pending_reports}
                </span>
              </.link>
            </div>
          </div>
        </nav>
      </aside>
      <div
        data-sidebar-overlay
        phx-click={close_menu()}
        class="pointer-events-none fixed inset-0 z-30 bg-black/50 opacity-0 transition-opacity duration-200 lg:hidden"
        aria-hidden="true"
      >
      </div>
      <div class="flex h-[100dvh] w-full flex-1 flex-col overflow-y-auto">
        <header class="sticky top-0 z-10 flex items-center justify-between gap-3 border-b border-neutral-200 bg-white px-3 py-3 sm:px-6 sm:py-4 lg:px-8">
          <div class="flex min-w-0 flex-1 items-center gap-2 sm:gap-3">
            <button
              type="button"
              phx-click={open_menu()}
              aria-label={t(:open_menu)}
              aria-controls="admin-sidebar"
              class="inline-flex h-11 w-11 flex-shrink-0 items-center justify-center rounded-md border border-neutral-300 text-neutral-700 hover:bg-neutral-100 lg:hidden"
            >
              ☰
            </button>
            <div class="flex min-w-0 flex-col">
              <span class="truncate text-sm text-neutral-900">
                {if @admin.display_name in [nil, ""], do: @admin.username, else: @admin.display_name}
              </span>
              <span class="truncate text-xs text-neutral-500">@{@admin.username}</span>
            </div>
          </div>
          <form method="post" action="/admin/logout" class="flex-shrink-0">
            <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
            <.button type="submit">{t(:logout)}</.button>
          </form>
        </header>
        <main id="main-content" tabindex="-1" class="flex-1 px-3 py-4 sm:px-6 sm:py-6 lg:px-8 lg:py-8">
          <div class="mx-auto w-full max-w-7xl">
            <.flash_message kind={:info} message={Phoenix.Flash.get(@flash, :info)} />
            <.flash_message kind={:error} message={Phoenix.Flash.get(@flash, :error)} />
            {render_slot(@inner_block)}
          </div>
        </main>
      </div>
    </div>
    """
  end

  # Меню на узком экране — командами LiveView: их изменения DOM переживают перерисовку страницы
  # (итоги проверок приходят сами), а свой JS LiveView стёр бы при первом же обновлении.
  @menu "[data-sidebar], [data-sidebar-overlay]"

  defp open_menu, do: JS.set_attribute({"data-open", ""}, to: @menu)
  defp close_menu, do: JS.remove_attribute("data-open", to: @menu)
end
