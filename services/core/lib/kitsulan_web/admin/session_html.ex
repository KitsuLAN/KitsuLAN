# SPDX-License-Identifier: AGPL-3.0-or-later
# Вёрстка — по образцу страницы входа панели администратора Fluxer (fluxer_admin,
# src/templates/pages/login.rs, © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.SessionHTML do
  @moduledoc "Вход в панель администратора по имени и паролю со вторым фактором (Р298, Р407)."

  use KitsulanWeb, :admin_html

  attr :error, :string, default: nil
  attr :username, :string, default: ""

  def login(assigns) do
    assigns = Map.put_new(assigns, :email_step, false)

    ~H"""
    <.card title={t(:login_title)} intro={t(:login_intro)} error={@error}>
      <form method="post" action="/admin/login" class="flex w-full flex-col gap-4">
        <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
        <.field name="username" label={t(:username)} value={@username} autocomplete="username" />
        <.field name="password" label={t(:password)} type="password" autocomplete="current-password" />
        <.field :if={@email_step} name="email_code" label={t(:email_code)} autocomplete="one-time-code" />
        <.button type="submit" variant={:primary}>{t(:sign_in)}</.button>
      </form>
    </.card>
    """
  end

  attr :error, :string, default: nil
  attr :ticket, :string, required: true

  def code(assigns) do
    ~H"""
    <.card title={t(:code_title)} intro={t(:code_intro)} error={@error}>
      <form :if={@options} data-passkey={@options} method="post" action="/admin/login/code" class="flex w-full flex-col gap-4">
        <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
        <input type="hidden" name="ticket" value={@ticket} />
        <input type="hidden" name="code" value="" />
        <.button type="submit" variant={:primary}>{t(:use_passkey)}</.button>
        <p hidden role="alert">{t(:passkey_failed)}</p>
      </form>
      <form method="post" action="/admin/login/code" class="flex w-full flex-col gap-4">
        <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />
        <input type="hidden" name="ticket" value={@ticket} />
        <.field name="code" label={t(:code)} autocomplete="one-time-code" />
        <.button type="submit" variant={:primary}>{t(:confirm)}</.button>
      </form>
    </.card>
    """
  end

  attr :title, :string, required: true
  attr :intro, :string, required: true
  attr :error, :string, default: nil
  slot :inner_block, required: true

  defp card(assigns) do
    ~H"""
    <main class="flex h-[100dvh] flex-col overflow-y-auto p-4">
      <div class="m-auto w-full max-w-sm rounded-xl border border-neutral-200 bg-white p-6 shadow-sm sm:p-8">
        <div class="flex flex-col items-center gap-6">
          <div class="flex flex-col items-center gap-2 text-center">
            <span class="text-xl font-bold tracking-tight text-kitsu">KitsuLAN</span>
            <h1 class="text-xl text-neutral-900 tracking-tight">{@title}</h1>
            <p class="text-sm text-neutral-600">{@intro}</p>
          </div>
          <div
            :if={@error}
            role="alert"
            class="w-full rounded-lg border border-red-200 bg-red-50 p-4 text-sm text-red-700"
          >
            {@error}
          </div>
          {render_slot(@inner_block)}
        </div>
      </div>
    </main>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :type, :string, default: "text"
  attr :value, :string, default: ""
  attr :rest, :global, include: ~w(autocomplete inputmode)

  defp field(assigns) do
    ~H"""
    <label class="flex flex-col gap-1.5 text-sm text-neutral-700">
      {@label}
      <input
        type={@type}
        name={@name}
        value={@value}
        required
        class="rounded-lg border border-neutral-300 px-3 py-2 text-base text-neutral-900 focus:border-kitsu focus:outline-none focus:ring-2 focus:ring-kitsu/25"
        {@rest}
      />
    </label>
    """
  end
end
