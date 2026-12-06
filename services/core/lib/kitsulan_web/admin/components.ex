# SPDX-License-Identifier: AGPL-3.0-or-later
# Вёрстка — по образцу панели администратора Fluxer (fluxer_admin, src/templates/components,
# © Fluxer Platform AB, AGPL-3.0-or-later): классы Tailwind перенесены, разметка переписана на HEEx.
defmodule KitsulanWeb.Admin.Components do
  @moduledoc """
  Общие куски страниц панели администратора (Р298): шапка страницы, карточка раздела, значок
  статуса, поле «название — значение», кнопки.
  """

  use Phoenix.Component

  use Phoenix.VerifiedRoutes,
    endpoint: KitsulanWeb.Endpoint,
    router: KitsulanWeb.Router,
    statics: KitsulanWeb.static_paths()

  import KitsulanWeb.Admin.Text, only: [t: 1, report_reason: 1]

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

  @doc "Таблица (по образцу `table.rs` fluxer_admin): столбцы — слоты `:col` с `label`."
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :row_id, :any, default: nil

  slot :col, required: true do
    attr :label, :string
    attr :muted, :boolean
  end

  def table(assigns) do
    ~H"""
    <div class="-mx-3 sm:mx-0">
      <div class="relative overflow-x-auto border-y border-neutral-200 bg-white sm:rounded-lg sm:border">
        <table id={@id} class="min-w-full divide-y divide-neutral-200">
          <thead class="bg-neutral-50">
            <tr>
              <th
                :for={col <- @col}
                class="whitespace-nowrap px-3 py-3 text-left text-xs uppercase tracking-wider text-neutral-600 sm:px-6"
              >
                {col[:label]}
              </th>
            </tr>
          </thead>
          <tbody class="divide-y divide-neutral-200 bg-white">
            <tr :for={row <- @rows} id={@row_id && @row_id.(row)} class="transition-colors hover:bg-neutral-50">
              <td
                :for={col <- @col}
                class={[
                  "px-3 py-3 text-sm sm:px-6",
                  if(col[:muted], do: "whitespace-nowrap text-neutral-500", else: "text-neutral-900")
                ]}
              >
                {render_slot(col, row)}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  @doc """
  Поле формы: `type` — `text`, `number`, `select` (`options` — `{подпись, значение}`) или
  `checkbox` (без галочки уходит `false`, с ней — `true`).
  """
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :type, :string, default: "text"
  attr :value, :any, default: nil
  attr :hint, :string, default: nil
  attr :options, :list, default: []
  attr :rest, :global, include: ~w(min max maxlength required autocomplete step)

  def form_field(%{type: "checkbox"} = assigns) do
    ~H"""
    <div class="flex flex-col gap-1">
      <label class="flex items-start gap-2 text-sm text-neutral-800">
        <input type="hidden" name={@name} value="false" />
        <input
          type="checkbox"
          name={@name}
          value="true"
          checked={@value == true}
          class="mt-0.5 h-4 w-4 rounded border-neutral-300"
          {@rest}
        />
        <span>{@label}</span>
      </label>
      <p :if={@hint} class="pl-6 text-xs text-neutral-500">{@hint}</p>
    </div>
    """
  end

  def form_field(%{type: "select"} = assigns) do
    ~H"""
    <label class="flex flex-col gap-1.5 text-sm text-neutral-700">
      {@label}
      <select
        name={@name}
        class="rounded-lg border border-neutral-300 bg-white px-3 py-2 text-base text-neutral-900 focus:border-neutral-500 focus:outline-none focus:ring-2 focus:ring-neutral-300"
        {@rest}
      >
        <option :for={{label, value} <- @options} value={value} selected={to_string(value) == to_string(@value)}>
          {label}
        </option>
      </select>
      <span :if={@hint} class="text-xs text-neutral-500">{@hint}</span>
    </label>
    """
  end

  def form_field(assigns) do
    ~H"""
    <label class="flex flex-col gap-1.5 text-sm text-neutral-700">
      {@label}
      <input
        type={@type}
        name={@name}
        value={@value}
        class="rounded-lg border border-neutral-300 bg-white px-3 py-2 text-base text-neutral-900 focus:border-neutral-500 focus:outline-none focus:ring-2 focus:ring-neutral-300"
        {@rest}
      />
      <span :if={@hint} class="text-xs text-neutral-500">{@hint}</span>
    </label>
    """
  end

  @doc "Имя человека: отображаемое, а нет — имя пользователя."
  @spec display_name(map()) :: String.t()
  def display_name(%{display_name: name, username: username}),
    do: if(name in [nil, ""], do: username, else: name)

  @doc "Ссылка на карточку человека: имя и `@имя_пользователя`."
  attr :user, :map, required: true

  def person_link(assigns) do
    ~H"""
    <.link
      navigate={~p"/admin/people/#{@user.id}"}
      class="flex flex-col rounded hover:underline focus:outline-none focus-visible:ring-2 focus-visible:ring-neutral-400"
    >
      <span class="font-medium wrap-anywhere">{display_name(@user)}</span>
      <span class="text-xs text-neutral-500 wrap-anywhere">@{@user.username}</span>
    </.link>
    """
  end

  @doc "Пометки человека (`Kitsulan.Admin.user_view/0`): администратор, отключён, удаляется, вы."
  attr :view, :map, required: true
  attr :self_id, :integer, required: true

  def person_marks(assigns) do
    ~H"""
    <div class="flex flex-wrap gap-1">
      <.badge :if={@view.user.id == @self_id} variant={:info}>{t(:mark_you)}</.badge>
      <.badge :if={@view.admin}>{t(:mark_admin)}</.badge>
      <.badge :if={@view.deactivated_at} variant={:danger}>{t(:mark_disabled)}</.badge>
      <.badge :if={@view.user.deleted_at} variant={:danger}>{t(:mark_deleted)}</.badge>
      <.badge :if={is_nil(@view.user.deleted_at) and @view.user.deletion_at} variant={:warning}>
        {t(:mark_deleting)}
      </.badge>
      <.badge :if={@view.totp} variant={:success}>{t(:mark_totp)}</.badge>
    </div>
    """
  end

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

  @doc "Состояние жалобы (Р365): ждёт решения или итог с датой."
  attr :report, :map, required: true

  def report_state(%{report: %{resolved_at: nil}} = assigns),
    do: ~H|<.badge variant={:warning}>{t(:report_pending)}</.badge>|

  def report_state(assigns) do
    ~H"""
    <div class="flex flex-col items-start gap-1">
      <.badge variant={if @report.resolution == :actioned, do: :success, else: :default}>
        {resolution_text(@report.resolution)}
      </.badge>
      <span class="text-xs text-neutral-500">{when_text(@report.resolved_at)}</span>
    </div>
    """
  end

  @doc """
  Последние жалобы человека или сообщества (Р365) — для их карточек: строка `Kitsulan.Reports.Review.list/3`;
  `more` — есть ещё, `all` — адрес очереди с отбором по ним.
  """
  attr :reports, :list, required: true
  attr :more, :boolean, default: false
  attr :all, :string, required: true

  def reports_brief(assigns) do
    ~H"""
    <p :if={@reports == []} class="text-sm text-neutral-500">{t(:entity_reports_none)}</p>
    <ul :if={@reports != []} class="flex flex-col divide-y divide-neutral-200">
      <li :for={row <- @reports} id={"brief-report-#{row.report.id}"} class="flex flex-wrap items-center gap-2 py-2 text-sm">
        <.badge :if={row.report.urgent} variant={:danger}>{t(:report_urgent)}</.badge>
        <.link navigate={~p"/admin/reports/#{row.report.id}"} class="text-neutral-900 hover:underline">
          {report_reason(row.report.reason)}
        </.link>
        <span class="text-xs text-neutral-500">{when_text(row.report.inserted_at)}</span>
        <.report_state report={row.report} />
      </li>
    </ul>
    <.link :if={@reports != []} navigate={@all} class="mt-2 inline-block text-sm text-neutral-900 underline">
      {t(:entity_reports_all)}
    </.link>
    """
  end

  @doc "Итог решения жалобы словами."
  @spec resolution_text(atom()) :: String.t()
  def resolution_text(:actioned), do: t(:resolution_actioned)
  def resolution_text(:no_violation), do: t(:resolution_no_violation)
  def resolution_text(:duplicate), do: t(:resolution_duplicate)

  @doc "Размер по-человечески: «512 Б», «3,4 МиБ», «1,2 ГиБ»; нет — «—»."
  @spec size_text(non_neg_integer() | nil) :: String.t()
  def size_text(nil), do: "—"
  def size_text(bytes) when bytes < 1024, do: "#{bytes} Б"

  def size_text(bytes) do
    {power, unit} =
      Enum.find([{4, "ТиБ"}, {3, "ГиБ"}, {2, "МиБ"}, {1, "КиБ"}], fn {power, _} ->
        bytes >= Integer.pow(1024, power)
      end)

    value = bytes / Integer.pow(1024, power)
    (:erlang.float_to_binary(value, decimals: 1) |> String.replace(".", ",")) <> " " <> unit
  end

  @doc "Время ISO 8601 — коротко, по UTC: «01.12.2026 06:37 UTC»; нет — «не было»."
  @spec when_text(String.t() | DateTime.t() | nil) :: String.t()
  def when_text(nil), do: t(:never)

  def when_text(%DateTime{} = time), do: Calendar.strftime(time, "%d.%m.%Y %H:%M UTC")
  def when_text(unix) when is_integer(unix), do: unix |> DateTime.from_unix!() |> when_text()

  def when_text(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, time, _offset} -> when_text(time)
      _ -> iso
    end
  end
end
