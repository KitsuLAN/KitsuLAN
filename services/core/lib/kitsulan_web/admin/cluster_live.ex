# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.Admin.ClusterLive do
  @moduledoc """
  «Кластер» панели администратора (Р343): узлы кластера ядра (Р342) — роли, вес, загрузка, номер
  Snowflake, сколько сообществ, личных каналов, сессий и соединений на каждом, память; кто лидер.
  Сведения узлы отдают сами (`Kitsulan.Cluster.nodes_info/0`), страница обновляется раз в 5 с. Без
  кластера — один этот узел.
  """

  use KitsulanWeb, :admin_live

  alias Kitsulan.Cluster

  @refresh_ms 5_000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_ms)
    {:ok, socket |> assign(page_title: t(:cluster_title)) |> assign_nodes()}
  end

  defp assign_nodes(socket),
    do:
      assign(socket,
        nodes: Cluster.nodes_info(),
        leader: Cluster.leader(),
        enabled: Cluster.enabled?()
      )

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_ms)
    {:noreply, assign_nodes(socket)}
  end

  @doc "Id строки узла: имя узла без `@` и точек — годится и в HTML, и в селектор."
  def row_id(node),
    do: "cluster-node-" <> String.replace(to_string(node), ~r/[^A-Za-z0-9_-]/, "-")

  defp role_text(:gateway), do: t(:cluster_role_gateway)
  defp role_text(:places), do: t(:cluster_role_places)

  defp load_text(load), do: :erlang.float_to_binary(load * 1.0, decimals: 2)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app admin={@admin} pending_reports={@pending_reports} active={:cluster} flash={@flash}>
      <.page_header title={t(:cluster_title)} description={t(:cluster_intro)} />

      <.section_card
        id="cluster-nodes"
        title={t(:cluster_nodes_title)}
        description={if @enabled, do: t(:cluster_nodes_intro, count: length(@nodes)), else: t(:cluster_off)}
      >
        <.table id="cluster-node-table" rows={@nodes} row_id={&row_id(&1.node)}>
          <:col :let={info} label={t(:col_cluster_node)}>
            <div class="flex flex-wrap items-center gap-2">
              <span class="font-mono text-xs wrap-anywhere">{info.node}</span>
              <.badge :if={info.node == @leader} variant={:info}>{t(:cluster_leader)}</.badge>
              <.badge :if={info.node == node()} variant={:default}>{t(:cluster_this)}</.badge>
              <.badge :if={info[:unreachable]} variant={:danger}>{t(:cluster_unreachable)}</.badge>
            </div>
          </:col>
          <:col :let={info} label={t(:col_cluster_roles)}>
            <span :if={info[:roles]} class="text-sm">
              {Enum.map_join(info.roles, ", ", &role_text/1)}
            </span>
          </:col>
          <:col :let={info} label={t(:col_cluster_power)}>
            <span :if={info[:weight]} class="text-sm">
              {t(:cluster_power, weight: info.weight, load: load_text(info.load), schedulers: info.schedulers)}
            </span>
          </:col>
          <:col :let={info} label={t(:col_cluster_places)}>
            <span :if={info[:guilds]} class="text-sm">
              {t(:cluster_places, guilds: info.guilds, direct: info.direct)}
            </span>
          </:col>
          <:col :let={info} label={t(:col_cluster_gateway)}>
            <span :if={info[:sessions]} class="text-sm">
              {t(:cluster_gateway, sessions: info.sessions, connections: info.connections)}
            </span>
          </:col>
          <:col :let={info} label={t(:col_cluster_node_extra)}>
            <span :if={info[:memory]} class="text-sm">
              {t(:cluster_extra, snowflake: info.snowflake, memory: size_text(info.memory))}
            </span>
          </:col>
        </.table>
      </.section_card>
    </Layouts.app>
    """
  end
end
