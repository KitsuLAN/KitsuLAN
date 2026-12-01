# SPDX-License-Identifier: AGPL-3.0-or-later
# Вёрстка — по образцу панели администратора Fluxer (fluxer_admin, src/templates/components,
# © Fluxer Platform AB, AGPL-3.0-or-later): классы Tailwind перенесены, разметка переписана на HEEx.
defmodule KitsulanWeb.Admin.Components do
  @moduledoc """
  Общие куски страниц панели администратора (Р298): шапка страницы, карточка раздела, значок
  статуса, поле «название — значение», кнопки.
  """

  use Phoenix.Component

  import KitsulanWeb.Admin.Text, only: [t: 1]

  @doc "Заголовок страницы с пояснением."
  attr :title, :string, required: true
  attr :description, :string, default: nil
  slot :actions

  def page_header(assigns) do
    ~H"""
    <div class="mb-6 flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between sm:gap-4">
      <div class="flex min-w-0 flex-1 flex-col gap-2">
        <h1 class="break-words font-bold text-2xl text-neutral-900 sm:text-3xl">{@title}</h1>
        <p :if={@description} class="max-w-4xl text-base text-neutral-600">{@description}</p>
      </div>
      <div :if={@actions != []} class="flex flex-shrink-0 flex-wrap items-center gap-2">
        {render_slot(@actions)}
      </div>
    </div>
    """
  end

  @doc "Карточка раздела: заголовок, пояснение, действия справа, содержимое."
  attr :title, :string, default: nil
  attr :description, :string, default: nil
  attr :id, :string, default: nil
  slot :actions
  slot :inner_block, required: true

  def section_card(assigns) do
    ~H"""
    <section id={@id} class="@container rounded-lg border border-neutral-200 bg-white p-6">
      <div class="flex flex-col gap-4">
        <div
          :if={@title || @actions != []}
          class="flex flex-col gap-2 @lg:flex-row @lg:items-start @lg:justify-between @lg:gap-4"
        >
          <div :if={@title} class="flex min-w-0 flex-col gap-1">
            <h2 class="text-base text-neutral-900 tracking-tight">{@title}</h2>
            <p :if={@description} class="text-sm font-normal text-neutral-500">{@description}</p>
          </div>
          <div :if={@actions != []} class="flex flex-shrink-0 flex-wrap items-center gap-1 sm:gap-2">
            {render_slot(@actions)}
          </div>
        </div>
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  @doc "Значок: `variant` — `:default`, `:success`, `:warning`, `:danger`, `:info`."
  attr :variant, :atom, default: :default
  slot :inner_block, required: true

  def badge(assigns) do
    ~H"""
    <span class={[
      "inline-flex items-center rounded-full border px-2.5 py-0.5 font-medium text-xs",
      badge_class(@variant)
    ]}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  defp badge_class(:success), do: "bg-green-100 text-green-700 border-green-200"
  defp badge_class(:warning), do: "bg-yellow-100 text-yellow-700 border-yellow-200"
  defp badge_class(:danger), do: "bg-red-100 text-red-700 border-red-200"
  defp badge_class(:info), do: "bg-blue-100 text-blue-700 border-blue-200"
  defp badge_class(_), do: "bg-neutral-100 text-neutral-700 border-neutral-200"

  @doc "Значок статуса проверки состояния (`Kitsulan.Health`) или службы."
  attr :status, :string, required: true

  def status_badge(assigns) do
    ~H"""
    <.badge variant={status_variant(@status)}>{status_label(@status)}</.badge>
    """
  end

  @doc "Беда ли этот статус: красный или жёлтый."
  @spec problem?(String.t()) :: boolean()
  def problem?(status), do: status_variant(status) in [:danger, :warning]

  defp status_variant(status) when status in ["ok", "available"], do: :success
  defp status_variant(status) when status in ["failed", "unavailable", "low"], do: :danger
  defp status_variant(status) when status in ["skewed", "stale"], do: :warning
  defp status_variant(_status), do: :default

  defp status_label(status) do
    case status do
      "ok" -> t(:status_ok)
      "skewed" -> t(:status_skewed)
      "low" -> t(:status_low)
      "failed" -> t(:status_failed)
      "stale" -> t(:status_stale)
      "off" -> t(:status_off)
      "available" -> t(:status_available)
      "unavailable" -> t(:status_unavailable)
      _ -> t(:status_unknown)
    end
  end

  @doc "Поле «название — значение» в списке `<dl>`."
  attr :label, :string, required: true
  slot :inner_block, required: true

  def data_field(assigns) do
    ~H"""
    <div class="flex flex-col gap-0.5 @md:flex-row @md:gap-4">
      <dt class="text-sm text-neutral-500 @md:w-44 @md:flex-shrink-0">{@label}</dt>
      <dd class="min-w-0 break-words text-sm text-neutral-900">{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  @doc "Кнопка: `variant` — `:primary`, `:secondary`, `:danger`."
  attr :variant, :atom, default: :secondary
  attr :type, :string, default: "button"
  attr :rest, :global, include: ~w(disabled form name value)
  slot :inner_block, required: true

  def button(assigns) do
    ~H"""
    <button
      type={@type}
      class={[
        "inline-flex items-center justify-center gap-2 rounded-lg px-4 py-2 font-medium text-sm",
        "transition-all duration-150 focus:outline-none focus-visible:ring-2 focus-visible:ring-offset-2",
        "disabled:cursor-not-allowed disabled:opacity-50",
        button_class(@variant)
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  defp button_class(:primary),
    do: "bg-neutral-900 text-white hover:bg-neutral-800 focus-visible:ring-neutral-900"

  defp button_class(:danger),
    do: "bg-red-600 text-white hover:bg-red-700 focus-visible:ring-red-600"

  defp button_class(_),
    do:
      "border border-neutral-300 bg-white text-neutral-700 hover:border-neutral-400 hover:text-neutral-900 focus-visible:ring-neutral-400"

  @doc "Сообщение над страницей: `kind` — `:info` или `:error`."
  attr :kind, :atom, required: true
  attr :message, :string, default: nil

  def flash_message(assigns) do
    ~H"""
    <div
      :if={@message}
      role="alert"
      class={[
        "mb-4 rounded-lg border px-4 py-3 text-sm sm:mb-6",
        @kind == :error && "border-red-200 bg-red-50 text-red-800",
        @kind == :info && "border-green-200 bg-green-50 text-green-800"
      ]}
    >
      {@message}
    </div>
    """
  end

  @doc "Время ISO 8601 — коротко, по UTC: «01.12.2026 06:37 UTC»; нет — «не было»."
  @spec when_text(String.t() | DateTime.t() | nil) :: String.t()
  def when_text(nil), do: t(:never)

  def when_text(%DateTime{} = time), do: Calendar.strftime(time, "%d.%m.%Y %H:%M UTC")

  def when_text(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, time, _offset} -> when_text(time)
      _ -> iso
    end
  end
end
