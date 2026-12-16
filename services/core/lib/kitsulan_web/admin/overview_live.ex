# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.Admin.OverviewLive do
  @moduledoc """
  «Обзор» панели администратора (Р298): состояние сервера (`Kitsulan.Health` — часы, диск, бэкап,
  хранилище файлов, Р299), отвечает ли LiveKit, версия, числа и сборка веб-клиента. Состояние приходит само:
  страница подписана на итоги проверок. «Проверить сейчас» — не дожидаясь срока.
  """

  use KitsulanWeb, :admin_live

  alias Kitsulan.{Admin, Audit, ClientBuild, Health, Instance}

  @service_timeout_ms 2_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Kitsulan.PubSub, Health.topic())

    socket =
      socket
      |> assign(:page_title, t(:overview_title))
      |> assign(:health, Health.report())
      |> assign(:checking, MapSet.new())
      |> assign(:voice, "unknown")
      |> assign(:build, Kitsulan.BuildInfo.info())
      |> assign(:client_build, ClientBuild.expected())
      |> assign_numbers()

    {:ok, if(connected?(socket), do: start_services(socket), else: socket)}
  end

  defp assign_numbers(socket) do
    settings = Instance.settings()

    socket
    |> assign(
      :numbers,
      Map.take(Admin.status(), [:users, :deactivated_users, :admins, :active_devices, :guilds])
    )
    |> assign(:instance_name, settings.name)
    |> assign(:registration, settings.registration_mode)
  end

  defp start_services(socket) do
    start_async(socket, :voice, fn ->
      service_status(Kitsulan.Voice.LiveKit.ready(@service_timeout_ms))
    end)
  end

  defp service_status(:ok), do: "available"
  defp service_status(:off), do: "off"
  defp service_status(_), do: "unavailable"

  @impl true
  def handle_event("check", %{"name" => name}, socket) do
    name = String.to_existing_atom(name)

    socket =
      socket
      |> update(:checking, &MapSet.put(&1, name))
      |> start_async({:check, name}, fn -> Health.check_now(name) end)

    {:noreply, socket}
  end

  def handle_event("refresh_services", _params, socket) do
    {:noreply, start_services(socket)}
  end

  def handle_event("clients_reload", _params, socket) do
    :ok = ClientBuild.reload_all()
    Audit.instance!({:panel, socket.assigns.admin.id}, %{kind: "clients.reload"})
    {:noreply, put_flash(socket, :info, t(:clients_reload_sent))}
  end

  def handle_event("clients_update", %{"urgent" => urgent}, socket) do
    urgent = urgent == "true"

    case ClientBuild.announce(urgent) do
      :ok ->
        build = ClientBuild.expected()

        Audit.instance!({:panel, socket.assigns.admin.id}, %{
          kind: "clients.update",
          target_kind: "client_build",
          changes: %{"build" => [nil, build], "urgent" => [nil, urgent]}
        })

        message = if urgent, do: :clients_sent_now, else: :clients_sent
        {:noreply, put_flash(socket, :info, t(message, build: build))}

      {:error, :unknown} ->
        {:noreply, put_flash(socket, :error, t(:clients_unknown))}
    end
  end

  @impl true
  def handle_async(:voice, {:ok, status}, socket), do: {:noreply, assign(socket, :voice, status)}

  def handle_async(:voice, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, :voice, "unavailable")}

  def handle_async({:check, name}, _result, socket),
    do: {:noreply, update(socket, :checking, &MapSet.delete(&1, name))}

  @impl true
  def handle_info({:health, name, report}, socket),
    do: {:noreply, update(socket, :health, &Map.put(&1, name, report))}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:overview} flash={@flash}>
      <.page_header title={t(:overview_title)} description={t(:overview_intro, name: @instance_name)} />

      <div class="grid gap-4 lg:grid-cols-2 2xl:grid-cols-4">
        <.section_card id="health-clock" title={t(:clock_title)} description={t(:clock_intro)}>
          <:actions><.check_button name={:clock} checking={@checking} /></:actions>
          <.clock report={@health.clock} />
        </.section_card>

        <.section_card id="health-disk" title={t(:disk_title)} description={t(:disk_intro)}>
          <:actions><.check_button name={:disk} checking={@checking} /></:actions>
          <.disk report={@health.disk} />
        </.section_card>

        <.section_card id="health-backup" title={t(:backup_title)} description={t(:backup_intro)}>
          <:actions><.check_button name={:backup} checking={@checking} /></:actions>
          <.backup report={@health.backup} />
        </.section_card>

        <.section_card id="health-files" title={t(:files_title)} description={t(:files_intro)}>
          <:actions><.check_button name={:files} checking={@checking} /></:actions>
          <.files report={@health.files} />
        </.section_card>
      </div>

      <div class="mt-4 grid gap-4 lg:grid-cols-2">
        <.section_card id="service-voice" title={t(:voice_title)}>
          <:actions>
            <.button phx-click="refresh_services">{t(:check_now)}</.button>
          </:actions>
          <.service status={@voice} />
        </.section_card>
      </div>

      <div class="mt-4 grid gap-4 lg:grid-cols-2">
        <.section_card id="server" title={t(:server_title)}>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:version)}>{@build.display_version}</.data_field>
            <.data_field label={t(:commit)}>
              <span class="font-mono">{@build.commit}</span>
            </.data_field>
            <.data_field label={t(:commit_time)}>{when_text(@build.commit_time)}</.data_field>
            <.data_field label={t(:built_at)}>{when_text(@build.built_at)}</.data_field>
            <.data_field :if={@build.dirty} label={t(:dirty)}>{t(:yes)}</.data_field>
            <.data_field label={t(:registration)}>{registration(@registration)}</.data_field>
          </dl>
        </.section_card>

        <.section_card id="numbers" title={t(:numbers_title)}>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:users)}>
              {@numbers.users}
              <span :if={@numbers.deactivated_users > 0} class="text-neutral-500">
                · {t(:users_deactivated, count: @numbers.deactivated_users)}
              </span>
            </.data_field>
            <.data_field label={t(:admins)}>{@numbers.admins}</.data_field>
            <.data_field label={t(:devices)}>{@numbers.active_devices}</.data_field>
            <.data_field label={t(:guilds)}>{@numbers.guilds}</.data_field>
          </dl>
        </.section_card>
      </div>

      <div class="mt-4">
        <.section_card id="clients" title={t(:clients_title)} description={t(:clients_intro)}>
          <p :if={@client_build == ""} class="text-sm text-neutral-500">{t(:clients_unknown)}</p>
          <div :if={@client_build != ""} class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
            <dl><.data_field label={t(:clients_build)}><span class="font-mono">{@client_build}</span></.data_field></dl>
            <div class="flex flex-wrap gap-2">
              <.button phx-click="clients_update" phx-value-urgent="false">{t(:clients_offer)}</.button>
              <.button
                variant={:danger}
                phx-click="clients_update"
                phx-value-urgent="true"
                data-confirm={t(:clients_now_confirm)}
              >
                {t(:clients_now)}
              </.button>
            </div>
          </div>
          <div class="mt-4 flex flex-col gap-3 border-t border-neutral-200 pt-4 sm:flex-row sm:items-center sm:justify-between">
            <p class="text-sm text-neutral-500">{t(:clients_reload_hint)}</p>
            <.button
              variant={:danger}
              phx-click="clients_reload"
              data-confirm={t(:clients_reload_confirm)}
            >
              {t(:clients_reload)}
            </.button>
          </div>
        </.section_card>
      </div>
    </Layouts.app>
    """
  end

  attr :name, :atom, required: true
  attr :checking, :any, required: true

  defp check_button(assigns) do
    ~H"""
    <.button phx-click="check" phx-value-name={@name} disabled={MapSet.member?(@checking, @name)}>
      {if MapSet.member?(@checking, @name), do: t(:checking), else: t(:check_now)}
    </.button>
    """
  end

  attr :report, :map, required: true

  defp clock(assigns) do
    ~H"""
    <dl class="flex flex-col gap-2">
      <.data_field label={t(:clock_offset)}>
        <.status_badge status={@report.status} />
        <span :if={@report[:offset_ms]} class="ml-2">{offset(@report.offset_ms)}</span>
      </.data_field>
      <.data_field label={t(:checked_at)}>{when_text(@report[:checked_at])}</.data_field>
      <.data_field :if={(@report[:sources] || []) != []} label={t(:clock_sources)}>
        <ul class="flex flex-col gap-0.5">
          <li :for={source <- @report.sources} class="font-mono text-xs">
            {source.source}: {if source[:offset_ms], do: "#{source.offset_ms} мс", else: source.error}
          </li>
        </ul>
      </.data_field>
    </dl>
    """
  end

  attr :report, :map, required: true

  defp disk(assigns) do
    ~H"""
    <dl class="flex flex-col gap-2">
      <.data_field label={t(:disk_free)}>
        <.status_badge status={@report.status} />
        <span :if={@report[:free_bytes]} class="ml-2">
          {t(:disk_free_value,
            free: gib(@report.free_bytes),
            total: gib(@report.total_bytes),
            percent: percent(@report.free_bytes, @report.total_bytes)
          )}
        </span>
      </.data_field>
      <.data_field label={t(:checked_at)}>{when_text(@report[:checked_at])}</.data_field>
      <.data_field :if={@report[:error]} label={t(:backup_problem)}>{@report.error}</.data_field>
    </dl>
    """
  end

  attr :report, :map, required: true

  defp backup(assigns) do
    ~H"""
    <dl class="flex flex-col gap-2">
      <.data_field label={t(:backup_title)}><.status_badge status={@report.status} /></.data_field>
      <p :if={@report.status == "off"} class="text-sm text-neutral-500">{t(:backup_off)}</p>
      <%= if @report.status != "off" do %>
        <.data_field :if={@report[:problem]} label={t(:backup_problem)}>{@report.problem}</.data_field>
        <.data_field label={t(:backup_last)}>{when_text(@report[:last_backup_at])}</.data_field>
        <.data_field label={t(:backup_attempt)}>{when_text(@report[:last_attempt_at])}</.data_field>
        <.data_field label={t(:backup_check)}>{when_text(@report[:last_check_at])}</.data_field>
        <.data_field label={t(:backup_read_check)}>{when_text(@report[:last_read_check_at])}</.data_field>
        <.data_field label={t(:backup_restore_check)}>
          {when_text(@report[:last_restore_check_at])}
        </.data_field>
      <% end %>
    </dl>
    """
  end

  attr :report, :map, required: true

  defp files(assigns) do
    ~H"""
    <dl class="flex flex-col gap-2">
      <.data_field label={t(:files_used)}>
        <.status_badge status={@report.status} />
        <span :if={@report[:used_bytes]} class="ml-2">
          {if @report[:budget_bytes],
            do:
              t(:files_used_value,
                used: size_text(@report.used_bytes),
                budget: size_text(@report.budget_bytes)
              ),
            else: size_text(@report.used_bytes)}
        </span>
      </.data_field>
      <p :if={@report.status == "off"} class="text-sm text-neutral-500">{t(:service_off)}</p>
      <.data_field :if={@report[:problem]} label={t(:backup_problem)}>{@report.problem}</.data_field>
      <p :if={@report[:outdated]} class="text-sm text-neutral-500">{t(:files_outdated)}</p>
      <.data_field :if={@report[:releases_pending]} label={t(:files_releases)}>
        {@report.releases_pending}
      </.data_field>
      <.data_field label={t(:checked_at)}>{when_text(@report[:checked_at])}</.data_field>
      <.link
        :if={@report.status != "off"}
        navigate={~p"/admin/files"}
        class="text-sm text-neutral-600 underline hover:text-neutral-900"
      >
        {t(:files_more)}
      </.link>
    </dl>
    """
  end

  attr :status, :string, required: true

  defp service(assigns) do
    ~H"""
    <div class="flex items-center gap-2">
      <.status_badge status={@status} />
      <span :if={@status == "off"} class="text-sm text-neutral-500">{t(:service_off)}</span>
    </div>
    """
  end

  defp offset(ms) when ms > 0, do: t(:clock_behind, ms: ms)
  defp offset(ms), do: t(:clock_ahead, ms: abs(ms))

  defp gib(bytes), do: :erlang.float_to_binary(bytes / 1_073_741_824, decimals: 1)
  defp percent(_free, 0), do: 0
  defp percent(free, total), do: round(free * 100 / total)

  defp registration(:open), do: t(:registration_open)
  defp registration(:invite_only), do: t(:registration_invite_only)
  defp registration(_), do: t(:registration_closed)
end
