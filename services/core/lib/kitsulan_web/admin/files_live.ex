# SPDX-License-Identifier: AGPL-3.0-or-later
# Раскладка — по образцу страниц узлов панели администратора Fluxer (fluxer_admin,
# src/templates/pages/gateway.rs и voice_servers.rs, © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.FilesLive do
  @moduledoc """
  «Файлы» панели администратора (Р299): узел Kitsunebi (`Kitsulan.Files.Node.stats/0` — место,
  файлы, большие файлы, рой, обслуживание, версия), проверка «Хранилище файлов»
  (`Kitsulan.Health.Files`), очередь снятия ссылок ядра, квоты больших файлов с теми, кто занял больше
  всех, и правила размещения — списком: правят их в клиенте. Узел спрашивается фоном: страница
  открывается сразу.
  """

  use KitsulanWeb, :admin_live

  import Ecto.Query

  alias Kitsulan.{Admin, Error, Health, Releases, Repo}
  alias Kitsulan.Files.{Holds, Node, Placement}
  alias Kitsulan.Guilds.{Channel, Guild, Role}
  alias Kitsulan.Identity.User

  alias KitsulanWeb.Admin.Knd1Panel

  @top 10
  @mib 1024 * 1024
  @gib 1024 * @mib

  # Выключатели формы «Настройки файлов» (Р299, Р307, Р357).
  @file_switches ~w(link_previews public_files torrent_tracker)

  # Поля формы «Настройки файлов»: настройка, единица в форме.
  @file_settings [
    {"max_attachment_bytes", @mib},
    {"large_attachment_bytes", @mib},
    {"large_quota_user_bytes", @gib},
    {"large_quota_guild_bytes", @gib}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Kitsulan.PubSub, Health.topic())

    socket =
      socket
      |> assign(
        page_title: t(:nav_files),
        node: :loading,
        knd1: :loading,
        jobs: :loading,
        cursors: [0],
        poll: nil,
        health: Health.report(:files)
      )
      |> assign_core()

    {:ok, if(connected?(socket), do: ask_node(socket), else: socket)}
  end

  defp ask_node(socket) do
    socket
    |> assign(knd1: :loading)
    |> start_async(:node, &Node.stats/0)
    |> ask_knd1([0])
  end

  defp ask_knd1(socket, [cursor | _] = cursors) do
    if socket.assigns.poll, do: Process.cancel_timer(socket.assigns.poll)

    socket
    |> assign(cursors: cursors, poll: nil)
    |> start_async(:knd1, fn ->
      with {:ok, config} <- Node.knd1() do
        jobs =
          case Node.knd1_releases(cursor) do
            {:ok, rows} -> rows
            {:error, reason} -> reason
          end

        {:ok, config, jobs}
      end
    end)
  end

  defp assign_core(socket) do
    {pending, oldest} = Health.Files.releases()
    people = Holds.top(:user, @top)
    guilds = Holds.top(:guild, @top)

    assign(socket,
      releases: %{pending: pending, oldest: oldest && DateTime.from_naive!(oldest, "Etc/UTC")},
      quotas: Holds.quotas(),
      top_people: with_records(people, User),
      top_guilds: with_records(guilds, Guild),
      rules: Placement.get().rules |> describe_rules(),
      settings: Admin.settings(),
      public_releases: with_guilds(Releases.list()),
      files_url: Kitsulan.Files.url(),
      internal_url:
        case Kitsulan.Files.internal_base() do
          {:ok, url} -> url
          _ -> nil
        end
    )
  end

  defp actor(socket), do: {:panel, socket.assigns.admin.id}

  defp with_guilds(releases) do
    names =
      Repo.all(
        from g in Guild,
          where: g.id in ^Enum.map(releases, & &1.guild_id),
          select: {g.id, g.name}
      )
      |> Map.new()

    for release <- releases, do: Map.put(release, :guild, names[release.guild_id])
  end

  defp with_records(rows, schema) do
    records = Repo.all(from r in schema, where: r.id in ^Enum.map(rows, &elem(&1, 0)))
    by_id = Map.new(records, &{&1.id, &1})
    for {id, bytes} <- rows, by_id[id], do: %{record: by_id[id], bytes: bytes}
  end

  @impl true
  def handle_event("refresh", _params, socket),
    do: {:noreply, socket |> assign(node: :loading) |> assign_core() |> ask_node()}

  # Меняются только тронутые поля — сравнение с тем, что форма показала. Большое вложение не больше
  # предельного: если оба растут, сначала предел, если падают — сначала большое.
  def handle_event("save_files", params, socket) do
    current = socket.assigns.settings

    changes =
      for {name, unit} <- @file_settings,
          raw = String.trim(params[name] || ""),
          raw != units(current[name], unit) do
        {name, unit, raw}
      end

    order =
      if bytes_of(changes, "large_attachment_bytes") > current["max_attachment_bytes"],
        do: ["max_attachment_bytes"],
        else: ["large_attachment_bytes"]

    changes = Enum.sort_by(changes, fn {name, _, _} -> if name in order, do: 0, else: 1 end)

    switches =
      for name <- @file_switches,
          value = if(params[name] == "true", do: "true", else: "false"),
          value != to_string(current[name]),
          do: {name, value}

    result =
      Enum.reduce_while(changes, :ok, fn {name, unit, raw}, :ok ->
        with {:ok, bytes} <- parse_units(raw, unit, name),
             {:ok, _} <- Admin.set_setting(actor(socket), name, to_string(bytes)) do
          {:cont, :ok}
        else
          error -> {:halt, error}
        end
      end)

    result =
      Enum.reduce_while(switches, result, fn
        {name, value}, :ok ->
          case Admin.set_setting(actor(socket), name, value) do
            {:ok, _} -> {:cont, :ok}
            error -> {:halt, error}
          end

        _switch, error ->
          {:halt, error}
      end)

    case result do
      :ok ->
        {:noreply, socket |> put_flash(:info, t(:saved)) |> assign_core()}

      {:error, %Error{} = error} ->
        {:noreply, socket |> put_flash(:error, error.message) |> assign_core()}
    end
  end

  def handle_event("withdraw_release", %{"guild" => guild, "name" => name}, socket) do
    case Admin.withdraw_release(actor(socket), String.to_integer(guild), name) do
      {:ok, _pts} ->
        {:noreply, socket |> put_flash(:info, t(:release_withdrawn_flash)) |> assign_core()}

      {:error, %Error{} = error} ->
        {:noreply, socket |> put_flash(:error, error.message) |> assign_core()}
    end
  end

  def handle_event("save_budget", %{"budget" => raw}, socket) do
    with {:ok, bytes} <- budget(String.trim(raw)),
         {:ok, _} <- Kitsulan.Files.Node.put_max_bytes(actor(socket), bytes) do
      {:noreply,
       socket |> put_flash(:info, t(:budget_saved)) |> assign(node: :loading) |> ask_node()}
    else
      {:error, %Error{} = error} -> {:noreply, put_flash(socket, :error, error.message)}
      {:error, _reason} -> {:noreply, put_flash(socket, :error, t(:node_unavailable))}
    end
  end

  def handle_event(
        "save_knd1",
        %{"automatic" => raw},
        %{assigns: %{knd1: %{"mode" => "source"}}} = socket
      )
      when raw in ["true", "false"] do
    case Node.put_knd1(actor(socket), raw == "true") do
      {:ok, config} ->
        {:noreply,
         socket
         |> assign(knd1: config)
         |> ask_knd1(socket.assigns.cursors)
         |> put_flash(:info, t(:knd1_saved))}

      {:error, _} ->
        {:noreply, socket |> put_flash(:error, t(:knd1_error)) |> ask_node()}
    end
  end

  def handle_event("save_knd1", _, socket),
    do: {:noreply, put_flash(socket, :error, t(:knd1_error))}

  def handle_event("knd1_page", %{"dir" => dir}, socket) do
    %{jobs: jobs, cursors: cursors} = socket.assigns

    next =
      case {dir, cursors} do
        {"next", _} when length(jobs) == 100 -> [List.last(jobs)["id"] | cursors]
        {"back", [_, _ | _]} -> tl(cursors)
        _ -> cursors
      end

    {:noreply, socket |> assign(jobs: :loading) |> ask_knd1(next)}
  end

  def handle_event("knd1_job", params, socket) do
    %{jobs: jobs, knd1: config, cursors: cursors} = socket.assigns

    result =
      with %{"action" => action, "id" => id} <- params,
           true <- is_map(config) and is_list(jobs),
           %{} = job <- Enum.find(jobs, &(to_string(&1["id"]) == id)),
           true <- action in Knd1Panel.actions(config["mode"], job["state"]) do
        Node.knd1_command(actor(socket), job["id"], action)
      else
        _ -> {:error, :conflict}
      end

    socket =
      case result do
        :ok -> put_flash(socket, :info, t(:knd1_accepted))
        {:error, :conflict} -> put_flash(socket, :error, t(:knd1_conflict))
        _ -> put_flash(socket, :error, t(:knd1_failed))
      end

    {:noreply, socket |> assign(jobs: :loading) |> ask_knd1(cursors)}
  end

  defp budget(""), do: {:ok, nil}
  defp budget(raw), do: parse_units(raw, @gib, "max_bytes")

  defp bytes_of(changes, name) do
    with {^name, unit, raw} <- List.keyfind(changes, name, 0),
         {:ok, bytes} <- parse_units(raw, unit, name) do
      bytes
    else
      _ -> 0
    end
  end

  # Число в единицах формы (МиБ, ГиБ), можно с дробью → байты.
  defp parse_units(raw, unit, name) do
    case Float.parse(String.replace(raw, ",", ".")) do
      {value, ""} when value > 0 -> {:ok, round(value * unit)}
      _ -> {:error, Error.invalid(name, t(:bad_number))}
    end
  end

  # Байты → число в единицах формы: целое, а не делится — с двумя знаками.
  defp units(nil, _unit), do: ""
  defp units(bytes, unit) when rem(bytes, unit) == 0, do: Integer.to_string(div(bytes, unit))

  defp units(bytes, unit),
    do: :erlang.float_to_binary(bytes / unit, [:compact, decimals: 2])

  @impl true
  def handle_async(:knd1, {:ok, {:ok, config, jobs}}, socket) do
    poll =
      if is_list(jobs) and
           (config["running"] == true or Enum.any?(jobs, &(&1["state"] == "pending"))) do
        :erlang.start_timer(3000, self(), :knd1)
      end

    {:noreply, assign(socket, knd1: config, jobs: jobs, poll: poll)}
  end

  def handle_async(:knd1, {:ok, {:error, reason}}, socket),
    do: {:noreply, assign(socket, knd1: reason, jobs: :unavailable)}

  def handle_async(:knd1, {:exit, _}, socket),
    do: {:noreply, assign(socket, knd1: :unavailable, jobs: :unavailable)}

  def handle_async(:node, {:ok, {:ok, stats}}, socket),
    do: {:noreply, assign(socket, node: stats)}

  def handle_async(:node, {:ok, {:error, reason}}, socket),
    do: {:noreply, assign(socket, node: reason)}

  def handle_async(:node, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, node: :unavailable)}

  @impl true
  def handle_info({:timeout, ref, :knd1}, %{assigns: %{poll: ref}} = socket),
    do: {:noreply, ask_knd1(socket, socket.assigns.cursors)}

  def handle_info({:timeout, _, :knd1}, socket), do: {:noreply, socket}

  def handle_info({:health, :files, report}, socket),
    do: {:noreply, assign(socket, health: report)}

  def handle_info({:health, _name, _report}, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:files} flash={@flash}>
      <.page_header title={t(:nav_files)} description={t(:files_page_intro)}>
        <:actions><.button phx-click="refresh">{t(:refresh)}</.button></:actions>
      </.page_header>

      <div class="grid gap-4 lg:grid-cols-2">
        <.section_card id="node" title={t(:node_title)}>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:node_state)}>
              <.status_badge status={@health.status} />
              <span :if={@health[:problem]} class="ml-2">{@health.problem}</span>
            </.data_field>
            <.data_field label={t(:checked_at)}>{when_text(@health[:checked_at])}</.data_field>
          </dl>
          <p :if={@node == :loading} class="text-sm text-neutral-500">{t(:node_loading)}</p>
          <p :if={@node == :off} class="text-sm text-neutral-500">{t(:node_off)}</p>
          <p :if={@node == :unavailable} class="text-sm text-red-700">{t(:node_unavailable)}</p>
          <p :if={@node == :outdated} class="text-sm text-neutral-500">{t(:files_outdated)}</p>
          <dl :if={is_map(@node)} class="flex flex-col gap-2">
            <.data_field label={t(:node_version)}>
              {@node["version"]["display_version"] || @node["version"]["version"]}
              <span :if={@node["version"]["core_version"]}>· kitsunebi-core {@node["version"]["core_version"]}</span>
              <span :if={!@node["version"]["display_version"]} class="font-mono">· {@node["version"]["commit"]}</span>
              <span :if={@node["version"]["dirty"]} class="text-neutral-500">· {t(:dirty)}</span>
            </.data_field>
            <.data_field label={t(:commit_time)}>{when_text(@node["version"]["commit_time"])}</.data_field>
            <.data_field label={t(:built_at)}>{when_text(@node["version"]["built_at"])}</.data_field>
            <.data_field label={t(:node_computed)}>{when_text(@node["computed_at"])}</.data_field>
          </dl>
        </.section_card>

        <.section_card :if={is_map(@node)} id="space" title={t(:space_title)}>
          <% space = @node["space"] %>
          <meter
            :if={space["budget_bytes"]}
            id="space-meter"
            class="h-3 w-full"
            min="0"
            max={space["budget_bytes"]}
            low={round(space["budget_bytes"] * 0.75)}
            high={round(space["budget_bytes"] * 0.9)}
            optimum="0"
            value={space["used_bytes"]}
          >
            {size_text(space["used_bytes"])}
          </meter>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:space_used)}>{size_text(space["used_bytes"])}</.data_field>
            <.data_field label={t(:space_budget)}>
              {if space["max_bytes"],
                do: t(:space_budget_set, bytes: size_text(space["budget_bytes"])),
                else: t(:space_budget_default, bytes: size_text(space["budget_bytes"]))}
            </.data_field>
            <.data_field :if={space["disk_total_bytes"]} label={t(:space_disk)}>
              {t(:space_disk_value,
                free: size_text(space["disk_free_bytes"]),
                total: size_text(space["disk_total_bytes"])
              )}
            </.data_field>
            <.data_field label={t(:space_shards)}>
              {t(:count_bytes, count: space["shards"], bytes: size_text(space["shard_bytes"]))}
            </.data_field>
            <.data_field label={t(:space_garbage)}>{size_text(space["garbage_bytes"])}</.data_field>
            <%!-- Где куски (Р345): на диске или в S3 с кешем; в S3 — ещё и то, что держится для бэкапа (Р346). --%>
            <.data_field label={t(:space_backend)}>
              {if space["backend"] == "s3",
                do: t(:space_backend_s3, cache: size_text(space["cache_bytes"])),
                else: t(:space_backend_disk)}
            </.data_field>
            <.data_field :if={space["backend"] == "s3"} label={t(:space_backup_kept)}>
              {if maintenance_keep = @node["maintenance"]["backup_keep_since"],
                do:
                  t(:space_backup_kept_value,
                    bytes: size_text(space["backup_kept_bytes"]),
                    since: when_text(maintenance_keep)
                  ),
                else: t(:space_backup_kept_none)}
            </.data_field>
          </dl>
          <form id="node-budget" phx-submit="save_budget" class="flex flex-col gap-3 border-t border-neutral-200 pt-4 sm:flex-row sm:items-end">
            <.form_field
              name="budget"
              type="number"
              label={t(:budget_gib)}
              value={units(space["max_bytes"], 1024 * 1024 * 1024)}
              hint={t(:budget_hint)}
              min="0"
              step="any"
            />
            <div><.button type="submit" variant={:primary}>{t(:save)}</.button></div>
          </form>
        </.section_card>
      </div>

      <div :if={@knd1 != :off} class="mt-4">
        <.section_card id="knd1" title={t(:knd1_title)}>
          <%= case @knd1 do %>
            <% %{"mode" => "source"} -> %>
              <form id="node-knd1" phx-submit="save_knd1" class="flex flex-col items-start gap-3">
                <.form_field
                  name="automatic"
                  type="checkbox"
                  label={t(:knd1_label)}
                  value={@knd1["automatic"]}
                  hint={t(:knd1_hint)}
                />
                <p :if={!@settings["public_files"]} class="text-sm text-neutral-500">{t(:knd1_public_off)}</p>
                <.button type="submit" variant={:primary}>{t(:save)}</.button>
              </form>
            <% %{"mode" => "apply-only"} -> %>
              {t(:knd1_mirror)}
            <% %{"mode" => "unavailable"} -> %>
              {t(:knd1_missing)}
            <% :loading -> %>
              {t(:node_loading)}
            <% :outdated -> %>
              {t(:knd1_old)}
            <% _ -> %>
              {t(:node_unavailable)}
          <% end %>
          <Knd1Panel.panel :if={is_map(@knd1)} config={@knd1} jobs={@jobs} back={@cursors != [0]} />
        </.section_card>
      </div>

      <div :if={is_map(@node)} class="mt-4 grid gap-4 lg:grid-cols-2">
        <.section_card id="node-files" title={t(:node_files_title)}>
          <% files = @node["files"] %>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:node_files_count)}>{files["files"]}</.data_field>
            <.data_field label={t(:node_files_contents)}>{files["contents"]}</.data_field>
            <.data_field label={t(:node_files_bytes)}>{size_text(files["bytes"])}</.data_field>
            <.data_field label={t(:node_files_images)}><.count_bytes pair={files["images"]} /></.data_field>
            <.data_field label={t(:node_files_videos)}><.count_bytes pair={files["videos"]} /></.data_field>
          </dl>
        </.section_card>

        <.section_card id="large" title={t(:large_title)} description={t(:large_intro)}>
          <% large = @node["large"] %>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:large_pinned)}><.count_bytes pair={large["pinned"]} /></.data_field>
            <.data_field label={t(:large_held)}><.count_bytes pair={large["held"]} /></.data_field>
            <.data_field label={t(:large_past)}><.count_bytes pair={large["past_term"]} /></.data_field>
            <.data_field label={t(:large_released)}><.count_bytes pair={large["released"]} /></.data_field>
          </dl>
        </.section_card>

        <.section_card id="swarm" title={t(:swarm_title)}>
          <% swarm = @node["swarm"] %>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:swarm_peer)}><.status_badge status={swarm["peer"]} /></.data_field>
            <.data_field label={t(:swarm_swarms)}>{swarm["swarms"]}</.data_field>
            <.data_field label={t(:swarm_people)}>{swarm["people"]}</.data_field>
            <.data_field label={t(:swarm_seeders)}>{swarm["seeders"]}</.data_field>
            <.data_field label={t(:swarm_probes)}>
              {t(:swarm_probes_value, ok: swarm["probes_ok"], failed: swarm["probes_failed"])}
            </.data_field>
            <.data_field label={t(:swarm_recalls)}>{swarm["recalls"]}</.data_field>
          </dl>
        </.section_card>

        <.section_card id="integrity" title={t(:integrity_title)} description={t(:integrity_intro)}>
          <% integrity = @node["integrity"] || %{} %>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:integrity_round)}>{when_text(integrity["round_done_at"])}</.data_field>
            <.data_field label={t(:integrity_checked)}>{size_text(integrity["checked_bytes"])}</.data_field>
            <.data_field label={t(:integrity_damaged)}>
              <.badge :if={(integrity["damaged_files"] || 0) > 0} variant={:danger}>
                {t(:integrity_damaged_value,
                  chunks: integrity["damaged_chunks"],
                  files: integrity["damaged_files"]
                )}
              </.badge>
              <span :if={(integrity["damaged_files"] || 0) == 0}>{t(:no)}</span>
            </.data_field>
          </dl>
          <p :if={(integrity["damaged_files"] || 0) > 0} class="text-sm text-neutral-600">
            {t(:integrity_repair)}
          </p>
        </.section_card>

        <.section_card id="maintenance" title={t(:maintenance_title)}>
          <% maintenance = @node["maintenance"] %>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:maintenance_last)}>
              <%= if last = maintenance["last"] do %>
                {when_text(last["at"])}:
                {t(:maintenance_last_value,
                  collected: last["collected"],
                  released: last["released"],
                  compacted: last["compacted"]
                )}
              <% else %>
                {t(:never)}
              <% end %>
            </.data_field>
            <.data_field label={t(:maintenance_next)}>{when_text(maintenance["next_at"])}</.data_field>
            <.data_field label={t(:maintenance_backup)}>
              {if maintenance["backup_hold"], do: t(:yes), else: t(:no)}
            </.data_field>
            <.data_field label={t(:maintenance_uploads)}>{@node["uploads"]}</.data_field>
            <.data_field label={t(:maintenance_previews)}>{@node["previews"]}</.data_field>
          </dl>
        </.section_card>
      </div>

      <div class="mt-4 grid gap-4 lg:grid-cols-2">
        <.section_card id="core-queue" title={t(:core_queue_title)} description={t(:core_queue_intro)}>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:core_queue_pending)}>{@releases.pending}</.data_field>
            <.data_field :if={@releases.oldest} label={t(:core_queue_oldest)}>
              {when_text(@releases.oldest)}
            </.data_field>
          </dl>
        </.section_card>

        <.section_card id="quotas" title={t(:quotas_title)} description={t(:quotas_intro)}>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:quota_user)}>{size_text(@quotas.user)}</.data_field>
            <.data_field label={t(:quota_guild)}>{size_text(@quotas.guild)}</.data_field>
          </dl>
          <h3 class="text-sm text-neutral-900">{t(:quota_top_people)}</h3>
          <p :if={@top_people == []} class="text-sm text-neutral-500">{t(:quota_none)}</p>
          <ul :if={@top_people != []} id="top-people" class="flex flex-col divide-y divide-neutral-200">
            <li :for={row <- @top_people} class="flex items-center justify-between gap-2 py-1.5 text-sm">
              <.person_link user={row.record} />
              <span>{size_text(row.bytes)}</span>
            </li>
          </ul>
          <h3 class="text-sm text-neutral-900">{t(:quota_top_guilds)}</h3>
          <p :if={@top_guilds == []} class="text-sm text-neutral-500">{t(:quota_none)}</p>
          <ul :if={@top_guilds != []} id="top-guilds" class="flex flex-col divide-y divide-neutral-200">
            <li :for={row <- @top_guilds} class="flex items-center justify-between gap-2 py-1.5 text-sm">
              <.link navigate={~p"/admin/guilds/#{row.record.id}"} class="hover:underline">
                {row.record.name}
              </.link>
              <span>{size_text(row.bytes)}</span>
            </li>
          </ul>
        </.section_card>
      </div>

      <div :if={is_map(@node)} class="mt-4">
        <.section_card id="node-config" title={t(:config_title)} description={t(:config_intro)}>
          <% config = @node["config"] || %{} %>
          <dl class="flex flex-col gap-2">
            <.data_field label={t(:config_files_url)}><.setting value={@files_url} /></.data_field>
            <.data_field label={t(:config_internal_url)}><.setting value={@internal_url} /></.data_field>
            <.data_field label={t(:config_public_url)}><.setting value={config["public_url"]} /></.data_field>
            <.data_field label={t(:config_cors)}><.setting value={config["cors_origins"]} /></.data_field>
            <.data_field label={t(:config_proxies)}><.setting value={config["trusted_proxies"]} /></.data_field>
            <.data_field label={t(:config_issuers)}>{config["trusted_issuers"]}</.data_field>
            <.data_field label={t(:config_peer)}>
              {cond do
                config["peer"] && config["peer_address"] ->
                  t(:config_peer_address, address: config["peer_address"])

                config["peer"] ->
                  t(:yes)

                true ->
                  t(:no)
              end}
            </.data_field>
          </dl>
        </.section_card>
      </div>

      <div class="mt-4">
        <.section_card id="file-settings" title={t(:file_settings_title)} description={t(:file_settings_intro)}>
          <form id="files-form" phx-submit="save_files" class="grid gap-4 @lg:grid-cols-2">
            <.form_field
              name="max_attachment_bytes"
              type="number"
              label={t(:max_attachment_mib)}
              value={units(@settings["max_attachment_bytes"], 1024 * 1024)}
              hint={t(:max_attachment_hint)}
              min="1"
              step="any"
            />
            <.form_field
              name="large_attachment_bytes"
              type="number"
              label={t(:large_attachment_mib)}
              value={units(@settings["large_attachment_bytes"], 1024 * 1024)}
              hint={t(:large_attachment_hint)}
              min="1"
              step="any"
            />
            <.form_field
              name="large_quota_user_bytes"
              type="number"
              label={t(:quota_user_gib)}
              value={units(@settings["large_quota_user_bytes"], 1024 * 1024 * 1024)}
              hint={t(:quota_hint)}
              min="0"
              step="any"
            />
            <.form_field
              name="large_quota_guild_bytes"
              type="number"
              label={t(:quota_guild_gib)}
              value={units(@settings["large_quota_guild_bytes"], 1024 * 1024 * 1024)}
              hint={t(:quota_hint)}
              min="0"
              step="any"
            />
            <div class="@lg:col-span-2">
              <.form_field
                name="link_previews"
                type="checkbox"
                label={t(:link_previews)}
                value={@settings["link_previews"]}
                hint={t(:link_previews_hint)}
              />
            </div>
            <div class="@lg:col-span-2">
              <.form_field
                name="public_files"
                type="checkbox"
                label={t(:public_files)}
                value={@settings["public_files"]}
                hint={t(:public_files_hint)}
              />
            </div>
            <div class="@lg:col-span-2">
              <.form_field
                name="torrent_tracker"
                type="checkbox"
                label={t(:torrent_tracker)}
                value={@settings["torrent_tracker"]}
                hint={t(:torrent_tracker_hint)}
              />
            </div>
            <div class="@lg:col-span-2"><.button type="submit" variant={:primary}>{t(:save)}</.button></div>
          </form>
        </.section_card>
      </div>

      <div class="mt-4">
        <.section_card id="releases" title={t(:releases_title)} description={t(:releases_intro)}>
          <p :if={@public_releases == []} class="text-sm text-neutral-500">{t(:releases_empty)}</p>
          <.table
            :if={@public_releases != []}
            id="public-releases"
            rows={@public_releases}
            row_id={&"release-#{&1.guild_id}-#{&1.name}"}
          >
            <:col :let={r} label={t(:col_release)}>
              <span class="font-medium">{r.name}</span>
              <span class="text-neutral-500"> · {r.guild || r.guild_id}</span>
            </:col>
            <:col :let={r} label={t(:col_release_seq)}>{r.seq}</:col>
            <:col :let={r} label={t(:col_release_files)}>
              {t(:count_bytes, count: r.files, bytes: size_text(r.bytes))}
            </:col>
            <:col :let={r} label={t(:col_release_state)}>
              {if r.withdrawn, do: t(:release_withdrawn), else: t(:release_published)}
            </:col>
            <:col :let={r} label="">
              <.button
                :if={not r.withdrawn}
                variant={:danger}
                phx-click="withdraw_release"
                phx-value-guild={r.guild_id}
                phx-value-name={r.name}
                data-confirm={t(:release_withdraw_confirm)}
              >
                {t(:release_withdraw)}
              </.button>
            </:col>
          </.table>
        </.section_card>
      </div>

      <div class="mt-4">
        <.section_card id="placement" title={t(:placement_title)} description={t(:placement_intro)}>
          <.table id="rules" rows={@rules} row_id={&"rule-#{&1.id}"}>
            <:col :let={rule} label={t(:col_rule)}>{rule.title}</:col>
            <:col :let={rule} label={t(:col_condition)}>{rule.condition}</:col>
            <:col :let={rule} label={t(:col_action)}>{rule.action}</:col>
          </.table>
        </.section_card>
      </div>
    </Layouts.app>
    """
  end

  attr :value, :any, required: true

  # Значение окружения: адрес или список адресов — моноширинно; нет — «не задан».
  defp setting(%{value: value} = assigns) when value in [nil, "", []],
    do: ~H|<span class="text-neutral-500">{t(:config_not_set)}</span>|

  defp setting(%{value: value} = assigns) when is_list(value),
    do: ~H|<span class="break-all font-mono text-xs">{Enum.join(@value, ", ")}</span>|

  defp setting(assigns), do: ~H|<span class="break-all font-mono text-xs">{@value}</span>|

  attr :pair, :map, required: true

  defp count_bytes(assigns) do
    ~H"""
    {t(:count_bytes, count: @pair["files"], bytes: size_text(@pair["bytes"]))}
    """
  end

  # Правила словами: условие и действие; места — по именам.
  defp describe_rules(rules) do
    names = fn schema, key ->
      ids = for rule <- rules, (id = rule[key] || 0) != 0, do: id
      Repo.all(from r in schema, where: r.id in ^ids, select: {r.id, r.name}) |> Map.new()
    end

    guilds = names.(Guild, "guild_id")
    roles = names.(Role, "role_id")
    channels = names.(Channel, "channel_id")

    for rule <- rules do
      %{
        id: rule["id"],
        title: rule["title"],
        condition: condition(rule, guilds, roles, channels),
        action: action(rule)
      }
    end
  end

  defp condition(%{"builtin" => "instance_admin"}, _guilds, _roles, _channels),
    do: t(:placement_admin)

  defp condition(rule, guilds, roles, channels) do
    parts =
      [
        place(rule["guild_id"], guilds, :placement_guild),
        place(rule["role_id"], roles, :placement_role),
        place(rule["channel_id"], channels, :placement_channel),
        (rule["size_above"] || 0) > 0 && t(:placement_size, size: size_text(rule["size_above"]))
      ]
      |> Enum.filter(& &1)

    if parts == [], do: t(:placement_any), else: Enum.join(parts, ", ")
  end

  defp place(id, _names, _key) when id in [nil, 0], do: false
  defp place(id, names, key), do: t(key, name: Map.get(names, id, to_string(id)))

  defp action(rule) do
    keep =
      case rule["keep"] do
        "forever" -> t(:placement_keep_forever)
        "until_swarm_healthy" -> t(:placement_keep_swarm)
        _ -> t(:placement_keep_days, days: rule["keep_days"])
      end

    [keep, t(:placement_healthy, people: rule["healthy_people"])]
    |> Kernel.++(if rule["outside_quota"], do: [t(:placement_outside)], else: [])
    |> Enum.join(", ")
  end
end
