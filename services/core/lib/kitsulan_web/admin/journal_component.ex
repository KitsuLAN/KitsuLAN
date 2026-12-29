# SPDX-License-Identifier: AGPL-3.0-or-later
# По образцу таблицы журнала панели администратора Fluxer (fluxer_admin,
# src/templates/pages/audit_logs_table.rs, © Fluxer Platform AB, AGPL-3.0-or-later).
defmodule KitsulanWeb.Admin.JournalComponent do
  @moduledoc """
  Журнал в панели администратора (Р298): записи `Kitsulan.Admin.journal/2` страницами — что и когда,
  кто и откуда, над чем, «было → стало» и причина. Один на «Журнал» инстанса и карточку сообщества:
  `scope` — чей журнал, `kind` — только этот вид, `page` — по сколько записей.
  """

  use KitsulanWeb, :admin_live_component

  import KitsulanWeb.Admin.Text, only: [t: 1, t: 2, audit_kind: 1, audit_reason: 2]

  alias Kitsulan.Admin

  @impl true
  def mount(socket), do: {:ok, assign(socket, kind: nil, page: 50, loaded: nil, entries: [])}

  # Перечитываем, только когда сменился журнал или отбор: страница перерисовывается и без этого.
  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    key = {socket.assigns.scope, socket.assigns.kind}

    if socket.assigns.loaded == key,
      do: {:ok, socket},
      else: {:ok, socket |> assign(loaded: key, entries: []) |> load(nil)}
  end

  @impl true
  def handle_event("more", _params, socket),
    do: {:noreply, load(socket, List.last(socket.assigns.entries).id)}

  defp load(socket, before_id) do
    page = socket.assigns.page

    found =
      Admin.journal(socket.assigns.scope,
        kind: socket.assigns.kind,
        before_id: before_id,
        limit: page + 1
      )

    assign(socket,
      entries: socket.assigns.entries ++ Enum.take(found, page),
      more: length(found) > page
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <p :if={@entries == []} class="py-8 text-center text-sm text-neutral-500">{t(:journal_empty)}</p>

      <.table :if={@entries != []} id={"#{@id}-entries"} rows={@entries} row_id={&"entry-#{&1.id}"}>
        <:col :let={entry} label={t(:col_action)}>
          <div class="flex flex-col items-start gap-1 whitespace-nowrap">
            <.badge variant={kind_variant(entry.kind)}>{audit_kind(entry.kind)}</.badge>
            <span class="text-xs text-neutral-500">{when_text(entry.inserted_at)}</span>
          </div>
        </:col>
        <:col :let={entry} label={t(:col_actor)}>
          <div class="flex flex-col gap-0.5">
            <.actor entry={entry} />
            <span class="text-xs text-neutral-500">{source(entry.source)}</span>
          </div>
        </:col>
        <:col :let={entry} label={t(:col_target)}><.target entry={entry} /></:col>
        <:col :let={entry} label={t(:col_details)}><.details entry={entry} /></:col>
      </.table>

      <div :if={@more} class="mt-4">
        <.button phx-click="more" phx-target={@myself}>{t(:more)}</.button>
      </div>
    </div>
    """
  end

  attr :entry, :map, required: true

  defp actor(%{entry: %{source: :server}} = assigns), do: ~H"<span>{t(:actor_server)}</span>"
  defp actor(%{entry: %{source: :cli}} = assigns), do: ~H"<span>{t(:actor_cli)}</span>"

  defp actor(%{entry: %{actor: nil}} = assigns),
    do: ~H"<span>{t(:actor_unknown, id: @entry.actor_id)}</span>"

  defp actor(assigns), do: ~H"<.person_link user={@entry.actor} />"

  attr :entry, :map, required: true

  defp target(%{entry: %{target_user: %{}}} = assigns),
    do: ~H"<.person_link user={@entry.target_user} />"

  # Жалоба (Р365) — ссылкой на её карточку: удалённая покажет «жалобы нет».
  defp target(%{entry: %{target_kind: "report"}} = assigns) do
    ~H"""
    <.link navigate={~p"/admin/reports/#{@entry.target_id}"} class="flex flex-col gap-0.5 hover:underline">
      <span>{t(:target_report)}</span>
      <span class="font-mono text-xs text-neutral-500">{@entry.target_id}</span>
    </.link>
    """
  end

  defp target(%{entry: %{target_kind: ""}} = assigns),
    do: ~H|<span class="text-neutral-500">—</span>|

  defp target(assigns) do
    ~H"""
    <div class="flex flex-col gap-0.5">
      <span>{target_label(@entry.target_kind, @entry.target_id)}</span>
      <span :if={@entry.target_id != 0} class="font-mono text-xs text-neutral-500">{@entry.target_id}</span>
    </div>
    """
  end

  attr :entry, :map, required: true

  defp details(assigns) do
    ~H"""
    <div class="flex min-w-48 flex-col gap-1 text-xs">
      <div :for={{field, change} <- Enum.sort(@entry.changes)} class="flex flex-wrap gap-x-1">
        <span class="font-mono text-neutral-500">{if field == "automatic_knd1", do: t(:knd1_label), else: field}:</span>
        <span class="break-all">{change_text(change)}</span>
      </div>
      <p :if={@entry.reason != ""}>
        <span class="text-neutral-500">{t(:journal_reason)}:</span> {audit_reason(@entry.kind, @entry.reason)}
      </p>
      <span :if={@entry.changes == %{} and @entry.reason == ""} class="text-neutral-500">—</span>
    </div>
    """
  end

  defp source(:rpc), do: t(:source_rpc)
  defp source(:panel), do: t(:source_panel)
  defp source(:cli), do: t(:source_cli)
  defp source(:server), do: t(:source_server)

  defp target_label("user", id), do: t(:actor_unknown, id: id)
  defp target_label("setting", _id), do: t(:target_setting)
  defp target_label("instance_invite", _id), do: t(:target_instance_invite)
  defp target_label("client_build", _id), do: t(:target_client_build)
  defp target_label("instance_home", _id), do: t(:target_instance_home)
  defp target_label("placement_policy", _id), do: t(:target_placement_policy)
  defp target_label("knd1_job", _id), do: t(:knd1_job)
  defp target_label("files_node", _id), do: t(:target_files_node)
  defp target_label("voice_node", _id), do: t(:target_voice_node)
  defp target_label("device", _id), do: t(:target_device)
  defp target_label(kind, _id), do: kind

  # «Было → стало» — `[было, стало]`; другое — как записано.
  defp change_text([before, after_value]),
    do: value_text(before) <> " → " <> value_text(after_value)

  defp change_text(other), do: value_text(other)

  defp value_text(nil), do: "—"
  defp value_text(true), do: t(:yes)
  defp value_text(false), do: t(:no)
  defp value_text(value) when is_binary(value), do: shorten(value)
  defp value_text(value) when is_number(value), do: to_string(value)
  defp value_text(value), do: value |> Jason.encode!() |> shorten()

  defp shorten(text),
    do: if(String.length(text) > 120, do: String.slice(text, 0, 120) <> "…", else: text)

  defp kind_variant(kind)
       when kind in ~w(user.deactivate user.delete user.access_reset report.message_delete),
       do: :danger

  defp kind_variant(kind)
       when kind in ~w(user.delete_requested user.sessions_close user.totp_remove instance.invite_revoke user.admin_revoke report.delete),
       do: :warning

  defp kind_variant(kind)
       when kind in ~w(user.reactivate user.admin_grant instance.invite_create report.resolve),
       do: :success

  defp kind_variant(kind)
       when kind in ~w(instance.settings instance.home_save placement.rules_save clients.update guild.ownership_inherited files.node_settings files.knd1 files.knd1_generate files.knd1_retry files.knd1_cancel),
       do: :info

  defp kind_variant(_kind), do: :default
end
