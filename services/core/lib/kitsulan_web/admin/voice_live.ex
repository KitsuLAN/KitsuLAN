# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.Admin.VoiceLive do
  @moduledoc """
  «Голос» панели администратора (Р341): голосовые узлы. «Основной» — LiveKit инстанса из Compose,
  только для чтения; узлы друзей добавляет администратор — и получает код настройки, которым друг
  ставит узел (`deploy/voice-node/setup.sh`). У каждого узла — живой ли он, звонков и людей на нём
  по последней сверке, «только зашифрованные звонки» и выключатель. Изменения — в журнал инстанса
  (`Kitsulan.Voice.Nodes`). Код настройки с секретом показывается один раз, до ухода со страницы.
  """

  use KitsulanWeb, :admin_live

  alias Kitsulan.Error
  alias Kitsulan.Voice.Nodes

  @refresh_ms 10_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)

    {:ok,
     socket
     |> assign(page_title: t(:voice_page_title), code: nil, core_url: KitsulanWeb.Endpoint.url())
     |> assign_nodes()}
  end

  defp assign_nodes(socket), do: assign(socket, nodes: Nodes.all())

  defp actor(socket), do: {:panel, socket.assigns.admin.id}

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, assign_nodes(socket)}
  end

  @impl true
  def handle_event("create", params, socket) do
    attrs = %{
      name: params["name"],
      emoji: params["emoji"],
      url: params["url"],
      api_url: params["api_url"],
      e2ee_only: params["e2ee_only"]
    }

    core_url = String.trim(params["core_url"] || "")

    case Nodes.create(actor(socket), attrs) do
      {:ok, node} ->
        {:noreply,
         socket
         |> assign(core_url: core_url, code: {node.name, Nodes.setup_code(node, core_url)})
         |> put_flash(:info, t(:voice_node_added))
         |> assign_nodes()}

      {:error, %Error{} = error} ->
        {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  def handle_event("toggle", %{"id" => id, "field" => field}, socket)
      when field in ["enabled", "e2ee_only"] do
    id = String.to_integer(id)
    node = Nodes.get(id)
    key = String.to_existing_atom(field)
    result = Nodes.update(actor(socket), id, %{key => not Map.fetch!(node, key)})
    {:noreply, socket |> result_flash(result, t(:saved)) |> assign_nodes()}
  end

  def handle_event("rotate", %{"id" => id}, socket) do
    case Nodes.rotate(actor(socket), String.to_integer(id)) do
      {:ok, node} ->
        code = {node.name, Nodes.setup_code(node, socket.assigns.core_url)}

        {:noreply,
         socket
         |> assign(code: code)
         |> put_flash(:info, t(:voice_node_rotated))
         |> assign_nodes()}

      error ->
        {:noreply, result_flash(socket, error, nil)}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    result = Nodes.delete(actor(socket), String.to_integer(id))
    {:noreply, socket |> result_flash(result, t(:voice_node_deleted)) |> assign_nodes()}
  end

  def handle_event("hide_code", _params, socket), do: {:noreply, assign(socket, code: nil)}

  defp result_flash(socket, {:error, %Error{} = error}, _ok),
    do: put_flash(socket, :error, error.message)

  defp result_flash(socket, _ok, message), do: put_flash(socket, :info, message)

  defp state_badge(assigns) do
    health = Nodes.health(assigns.node.id)
    assigns = assign(assigns, health: health)

    ~H"""
    <div class="flex flex-col gap-1">
      <span>
        <.badge :if={@health == nil} variant={:default}>{t(:voice_node_unchecked)}</.badge>
        <.badge :if={@health && @health.up} variant={:success}>{t(:voice_node_up)}</.badge>
        <.badge :if={@health && not @health.up} variant={:danger}>{t(:voice_node_down)}</.badge>
      </span>
      <span :if={@health && Map.has_key?(@health, :rooms)} class="text-xs text-neutral-500">
        {t(:voice_node_load, rooms: @health.rooms, participants: @health.participants)}
      </span>
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:voice} flash={@flash}>
      <.page_header title={t(:voice_page_title)} description={t(:voice_intro)} />

      <.section_card :if={@code} id="voice-code" title={t(:voice_code_title, name: elem(@code, 0))}>
        <div class="flex flex-col gap-3 text-sm text-neutral-700">
          <p>{t(:voice_code_intro)}</p>
          <pre class="overflow-x-auto rounded-lg bg-neutral-900 p-3 font-mono text-xs text-neutral-100"><code>deploy/voice-node/setup.sh {elem(@code, 1)}</code></pre>
          <p class="text-xs text-neutral-500">{t(:voice_code_secret)}</p>
          <div><.button phx-click="hide_code">{t(:voice_code_hide)}</.button></div>
        </div>
      </.section_card>

      <div class={["flex flex-col gap-4", @code && "mt-4"]}>
        <.section_card id="voice-nodes" title={t(:voice_nodes_title)} description={t(:voice_nodes_intro)}>
          <p :if={@nodes == []} class="py-8 text-center text-sm text-neutral-500">{t(:voice_nodes_none)}</p>

          <.table :if={@nodes != []} id="voice-node-table" rows={@nodes} row_id={&"voice-node-#{&1.id}"}>
            <:col :let={node} label={t(:col_voice_node)}>
              <div class="flex flex-wrap items-center gap-2">
                <span :if={node.emoji != ""}>{node.emoji}</span>
                <span class="font-medium">{node.name}</span>
                <.badge :if={node.builtin} variant={:info}>{t(:voice_node_builtin)}</.badge>
                <.badge :if={node.e2ee_only} variant={:warning}>{t(:voice_node_e2ee_only)}</.badge>
                <.badge :if={not node.enabled} variant={:default}>{t(:voice_node_disabled)}</.badge>
              </div>
            </:col>
            <:col :let={node} label={t(:col_voice_address)}>
              <span class="font-mono text-xs wrap-anywhere">{node.url}</span>
              <span :if={node.api_url != node.url and not node.builtin} class="block font-mono text-xs text-neutral-500 wrap-anywhere">
                {t(:voice_node_api, url: node.api_url)}
              </span>
            </:col>
            <:col :let={node} label={t(:col_voice_state)}>
              <.state_badge node={node} />
            </:col>
            <:col :let={node} label="">
              <div :if={not node.builtin} class="flex flex-wrap gap-2">
                <.button phx-click="toggle" phx-value-id={node.id} phx-value-field="enabled">
                  {if node.enabled, do: t(:voice_node_disable), else: t(:voice_node_enable)}
                </.button>
                <.button phx-click="toggle" phx-value-id={node.id} phx-value-field="e2ee_only">
                  {if node.e2ee_only, do: t(:voice_node_allow_all), else: t(:voice_node_only_e2ee)}
                </.button>
                <.button phx-click="rotate" phx-value-id={node.id} data-confirm={t(:voice_node_rotate_confirm)}>
                  {t(:voice_node_rotate)}
                </.button>
                <.button variant={:danger} phx-click="delete" phx-value-id={node.id} data-confirm={t(:voice_node_delete_confirm)}>
                  {t(:voice_node_delete)}
                </.button>
              </div>
            </:col>
          </.table>
        </.section_card>

        <.section_card id="voice-add" title={t(:voice_add_title)} description={t(:voice_add_intro)}>
          <form id="voice-node-form" phx-submit="create" class="flex max-w-xl flex-col gap-4">
            <.form_field name="name" label={t(:voice_field_name)} maxlength="40" required />
            <.form_field name="emoji" label={t(:voice_field_emoji)} hint={t(:voice_field_emoji_hint)} maxlength="16" />
            <.form_field name="url" label={t(:voice_field_url)} hint={t(:voice_field_url_hint)} required />
            <.form_field name="api_url" label={t(:voice_field_api_url)} hint={t(:voice_field_api_url_hint)} />
            <.form_field name="e2ee_only" type="checkbox" label={t(:voice_field_e2ee_only)} value={true} hint={t(:voice_field_e2ee_only_hint)} />
            <.form_field name="core_url" label={t(:voice_field_core_url)} value={@core_url} hint={t(:voice_field_core_url_hint)} required />
            <div><.button type="submit" variant={:primary}>{t(:voice_add)}</.button></div>
          </form>
        </.section_card>
      </div>
    </Layouts.app>
    """
  end
end
