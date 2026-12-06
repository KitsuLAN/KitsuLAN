defmodule KitsulanWeb.Rpc.ReportService do
  @moduledoc """
  Вызовы `kitsulan.report.v1.ReportService` — жалобы администраторам инстанса (паритет 2.4, Р365):
  форма жалобы и подача (`Kitsulan.Reports`). Подача — в общем ведре изменяющих команд человека, поверх
  него — пределы жалоб Fluxer (`Kitsulan.Reports`).
  """

  use KitsulanWeb.Connect.Service, name: "kitsulan.report.v1.ReportService"

  alias Kitsulan.{Error, Reports}
  alias Kitsulan.Report.V1, as: V1

  rpc "GetReportFlow", V1.GetReportFlowRequest, V1.GetReportFlowResponse
  rpc "SubmitReport", V1.SubmitReportRequest, V1.SubmitReportResponse

  @targets %{
    REPORT_TARGET_TYPE_MESSAGE: :message,
    REPORT_TARGET_TYPE_USER: :user,
    REPORT_TARGET_TYPE_GUILD: :guild
  }
  @target_types Map.new(@targets, fn {type, target} -> {target, type} end)

  def get_report_flow(%V1.GetReportFlowRequest{} = r, _ctx) do
    case Map.fetch(@targets, r.target_type) do
      {:ok, target} ->
        {:ok, flow(Reports.flow(target, r.locale))}

      :error ->
        {:error, Error.invalid("target_type", "неизвестная цель жалобы", reason: :unknown_value)}
    end
  end

  def submit_report(%V1.SubmitReportRequest{} = r, ctx) do
    with {:ok, target} <- target(r.target),
         {:ok, report} <-
           Reports.submit(
             ctx.user.id,
             target,
             r.revision_hash,
             Enum.map(r.steps, &step/1),
             r.locale
           ) do
      {:ok,
       %V1.SubmitReportResponse{
         report_id: report.id,
         reported_at_ms: DateTime.to_unix(report.inserted_at, :millisecond)
       }}
    end
  end

  defp target({:message, %V1.MessageReportTarget{} = t}),
    do: {:ok, {:message, %{channel_id: t.channel_id, message_id: t.message_id}}}

  defp target({:user, %V1.UserReportTarget{} = t}),
    do: {:ok, {:user, %{user_id: t.user_id, guild_id: t.guild_id}}}

  defp target({:guild, %V1.GuildReportTarget{} = t}),
    do: {:ok, {:guild, %{guild_id: t.guild_id, invite_code: t.invite_code}}}

  defp target(nil), do: {:error, Error.invalid("target", "нужна цель жалобы", reason: :required)}

  # Пустой вариант и пустой список — «нет» (`option_id`, `item_ids` у Fluxer необязательны).
  defp step(%V1.ReportFlowStep{} = s) do
    %{
      screen_id: s.screen_id,
      option_id: if(s.option_id == "", do: nil, else: s.option_id),
      item_ids: if(s.item_ids == [], do: nil, else: s.item_ids)
    }
  end

  defp flow(flow) do
    %V1.GetReportFlowResponse{
      target_type: Map.fetch!(@target_types, flow.target),
      revision_hash: flow.revision_hash,
      locale: flow.locale,
      start_screen_id: flow.start_screen_id,
      guidelines_url: flow.guidelines_url || "",
      screens: Enum.map(flow.screens, &screen/1),
      notices: Enum.map(flow.notices, &struct(V1.ReportFlowNotice, &1))
    }
  end

  defp screen(screen) do
    %V1.ReportFlowScreen{
      id: screen.id,
      title: screen.title,
      subtitle: screen.subtitle || "",
      urgent: screen.urgent,
      options:
        Enum.map(
          screen.options,
          &%V1.ReportFlowOption{id: &1.id, label: &1.label, outcome: outcome(&1.outcome)}
        ),
      checklist: screen.checklist && checklist(screen.checklist),
      next_screen_id: screen.next_screen_id || ""
    }
  end

  defp checklist(checklist) do
    %V1.ReportFlowChecklist{
      items:
        Enum.map(
          checklist.items,
          &%V1.ReportFlowChecklistItem{
            id: &1.id,
            label: &1.label,
            description: &1.description || ""
          }
        ),
      min_checked: checklist.min_checked,
      outcome: outcome(checklist.outcome)
    }
  end

  defp outcome({:screen, id}), do: %V1.ReportFlowOutcome{outcome: {:screen_id, id}}
  defp outcome({:submit, reason}), do: %V1.ReportFlowOutcome{outcome: {:reason, reason}}

  defp outcome({:end, notice_id}),
    do: %V1.ReportFlowOutcome{outcome: {:end, %V1.ReportFlowEnd{notice_id: notice_id || ""}}}

  defp outcome({:link, url}), do: %V1.ReportFlowOutcome{outcome: {:url, url}}
end
