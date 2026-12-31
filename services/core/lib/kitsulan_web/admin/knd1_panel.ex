# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.Admin.Knd1Panel do
  @moduledoc false
  use Phoenix.Component
  import KitsulanWeb.Admin.Components
  import KitsulanWeb.Admin.Text, only: [t: 1, t: 2]

  def actions(mode, "pending") when mode in ["source", "apply-only"], do: ["cancel"]
  def actions("source", "failed"), do: ["retry", "generate"]
  def actions("source", state) when state in ~w(available done cancelled), do: ["generate"]
  def actions(_, _), do: []

  defp variant("failed"), do: :danger
  defp variant("pending"), do: :warning
  defp variant("done"), do: :success
  defp variant(_), do: :default

  def panel(assigns) do
    ~H"""
    <div :if={is_map(@config["statistics"])} id="knd1-stats" class="mt-4 border-t border-neutral-200 pt-4">
      <% stats = @config["statistics"] %>
      <dl class="flex flex-col gap-2">
        <.data_field label={t(:knd1_cache)}>{size_text(stats["cache_bytes"])} / {size_text(@config["cache_limit"])}</.data_field>
        <.data_field label={t(:knd1_patches)}>{stats["patches"]}</.data_field>
        <.data_field label={t(:knd1_potential)}>{size_text(stats["potential_bytes"])}</.data_field>
        <.data_field label={t(:knd1_queue)}>{t(:knd1_load, active: if(@config["running"], do: 1, else: 0), waiting: @config["queued"])}</.data_field>
      </dl>
      <div :if={is_map(stats["usage"])} id="knd1-usage" class="mt-3">
        <% usage = stats["usage"] %>
        <dl class="flex flex-col gap-2">
          <.data_field label={t(:knd1_downloads)}>{usage["downloads"]}</.data_field>
          <.data_field label={t(:knd1_saved_payload)}>{size_text(usage["saved_payload_bytes"])}</.data_field>
          <.data_field label={t(:knd1_generation)}>{t(:knd1_duration, ms: usage["generation_ms"])}</.data_field>
        </dl>
        <p class="mt-2 text-sm text-neutral-500">{t(:knd1_usage_hint)}</p>
      </div>
      <details :if={@config["mode"] == "source" and is_integer(@config["bases"])} id="knd1-policy" class="mt-3 text-sm">
        <summary class="cursor-pointer">{t(:knd1_policy)}</summary>
        <dl class="mt-2 flex flex-col gap-2">
          <.data_field label={t(:knd1_bases)}>{@config["bases"]}</.data_field>
          <.data_field label={t(:knd1_evict)}>{if @config["evict"], do: t(:yes), else: t(:no)}</.data_field>
          <.data_field label={t(:knd1_price)}>{if @config["bytes_per_ms"] == 0, do: t(:knd1_free), else: @config["bytes_per_ms"]}</.data_field>
        </dl>
      </details>
      <details :if={is_map(stats["results"]) and stats["results"] != %{}} class="mt-3 text-sm">
        <summary class="cursor-pointer">{t(:knd1_results)}</summary>
        <dl class="mt-2 flex flex-col gap-2">
          <.data_field :for={{key, %{"count" => count, "elapsed_ms" => ms}} <- Enum.sort(stats["results"])}
            label={KitsulanWeb.Admin.Text.knd1_label(key)}>{t(:knd1_metric, count: count, ms: ms)}</.data_field>
        </dl>
      </details>
    </div>
    <div :if={@jobs != :outdated} id="knd1-jobs" class="mt-4 border-t border-neutral-200 pt-4">
      <div class="flex flex-wrap items-center justify-between gap-2">
        <h3 class="font-medium">{t(:knd1_jobs)}</h3>
        <.button phx-click="knd1_page" phx-value-dir="refresh">{t(:refresh)}</.button>
      </div>
      <%= cond do %>
        <% @jobs == :loading -> %>{t(:node_loading)}
        <% !is_list(@jobs) -> %>{t(:node_unavailable)}
        <% true -> %>
          <p class="mt-2 text-sm text-neutral-500">{if @jobs == [], do: t(:knd1_empty), else: t(:knd1_progress)}</p>
          <p :if={@jobs != [] and is_integer(@config["bases"]) and @config["bases"] > 1} class="mt-2 text-sm text-neutral-500">{t(:knd1_many)}</p>
          <article :for={job <- @jobs} id={"knd1-job-#{job["id"]}"} class="mt-3 rounded-lg border border-neutral-200 p-4">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <strong class="break-all">{job["name"]} · №{job["seq"]}</strong>
              <.badge variant={variant(job["state"])}>{KitsulanWeb.Admin.Text.knd1_label(job["state"])}</.badge>
            </div>
            <p class="break-all text-sm text-neutral-500">{job["namespace"]} · {String.slice(job["issuer"], 0, 20)}…</p>
            <p class="my-2 text-sm">{t(:knd1_counts, done: job["completed"], left: job["remaining"], errors: job["failed"])}</p>
            <p :if={job["state"] == "done" and job["completed"] == 0} class="mb-2 text-sm text-neutral-500">
              {t(:knd1_no_work)}
            </p>
            <p :if={job["state"] == "failed" and job["failed"] == 0} class="mb-2 text-sm text-neutral-500">
              {t(:knd1_plan_failed)}
            </p>
            <details class="break-all text-xs text-neutral-500">
              <summary class="cursor-pointer">{t(:knd1_job)} #{job["id"]} · {t(:knd1_manifests)}</summary>
              <p>{job["issuer"]}</p><p>{job["from"]} → {job["to"]}</p>
            </details>
            <div class="mt-2 flex flex-wrap gap-2">
              <.button :for={action <- actions(@config["mode"], job["state"])}
                phx-click="knd1_job" phx-value-id={job["id"]} phx-value-action={action}
                data-confirm={if action == "cancel", do: t(:knd1_confirm)}
                variant={if action == "cancel", do: :danger, else: :secondary}>
                {KitsulanWeb.Admin.Text.knd1_label(action)}
              </.button>
            </div>
          </article>
          <div class="mt-3 flex gap-2">
            <.button :if={@back} phx-click="knd1_page" phx-value-dir="back">{t(:knd1_back)}</.button>
            <.button :if={length(@jobs) == 100} phx-click="knd1_page" phx-value-dir="next">{t(:knd1_next)}</.button>
          </div>
      <% end %>
    </div>
    """
  end
end
