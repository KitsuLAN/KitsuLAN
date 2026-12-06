defmodule Kitsulan.Report.V1.ReportTargetType do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.report.v1.ReportTargetType",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :REPORT_TARGET_TYPE_UNSPECIFIED, 0
  field :REPORT_TARGET_TYPE_MESSAGE, 1
  field :REPORT_TARGET_TYPE_USER, 2
  field :REPORT_TARGET_TYPE_GUILD, 3
end

defmodule Kitsulan.Report.V1.GetReportFlowRequest do
  use Protobuf,
    full_name: "kitsulan.report.v1.GetReportFlowRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :target_type, 1,
    type: Kitsulan.Report.V1.ReportTargetType,
    json_name: "targetType",
    enum: true

  field :locale, 2, type: :string
end

defmodule Kitsulan.Report.V1.GetReportFlowResponse do
  use Protobuf,
    full_name: "kitsulan.report.v1.GetReportFlowResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :target_type, 1,
    type: Kitsulan.Report.V1.ReportTargetType,
    json_name: "targetType",
    enum: true

  field :revision_hash, 2, type: :string, json_name: "revisionHash"
  field :locale, 3, type: :string
  field :start_screen_id, 4, type: :string, json_name: "startScreenId"
  field :guidelines_url, 5, type: :string, json_name: "guidelinesUrl"
  field :screens, 6, repeated: true, type: Kitsulan.Report.V1.ReportFlowScreen
  field :notices, 7, repeated: true, type: Kitsulan.Report.V1.ReportFlowNotice
end

defmodule Kitsulan.Report.V1.ReportFlowScreen do
  use Protobuf,
    full_name: "kitsulan.report.v1.ReportFlowScreen",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :string
  field :title, 2, type: :string
  field :subtitle, 3, type: :string
  field :urgent, 4, type: :bool
  field :options, 5, repeated: true, type: Kitsulan.Report.V1.ReportFlowOption
  field :checklist, 6, type: Kitsulan.Report.V1.ReportFlowChecklist
  field :next_screen_id, 7, type: :string, json_name: "nextScreenId"
end

defmodule Kitsulan.Report.V1.ReportFlowOption do
  use Protobuf,
    full_name: "kitsulan.report.v1.ReportFlowOption",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :string
  field :label, 2, type: :string
  field :outcome, 3, type: Kitsulan.Report.V1.ReportFlowOutcome
end

defmodule Kitsulan.Report.V1.ReportFlowChecklist do
  use Protobuf,
    full_name: "kitsulan.report.v1.ReportFlowChecklist",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :items, 1, repeated: true, type: Kitsulan.Report.V1.ReportFlowChecklistItem
  field :min_checked, 2, type: :uint32, json_name: "minChecked"
  field :outcome, 3, type: Kitsulan.Report.V1.ReportFlowOutcome
end

defmodule Kitsulan.Report.V1.ReportFlowChecklistItem do
  use Protobuf,
    full_name: "kitsulan.report.v1.ReportFlowChecklistItem",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :string
  field :label, 2, type: :string
  field :description, 3, type: :string
end

defmodule Kitsulan.Report.V1.ReportFlowOutcome do
  @moduledoc """
  Куда ведёт вариант.
  """

  use Protobuf,
    full_name: "kitsulan.report.v1.ReportFlowOutcome",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :outcome, 0

  field :screen_id, 1, type: :string, json_name: "screenId", oneof: 0
  field :reason, 2, type: :string, oneof: 0
  field :end, 3, type: Kitsulan.Report.V1.ReportFlowEnd, oneof: 0
  field :url, 4, type: :string, oneof: 0
end

defmodule Kitsulan.Report.V1.ReportFlowEnd do
  use Protobuf,
    full_name: "kitsulan.report.v1.ReportFlowEnd",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :notice_id, 1, type: :string, json_name: "noticeId"
end

defmodule Kitsulan.Report.V1.ReportFlowNotice do
  use Protobuf,
    full_name: "kitsulan.report.v1.ReportFlowNotice",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :string
  field :title, 2, type: :string
  field :body, 3, type: :string
end

defmodule Kitsulan.Report.V1.ReportFlowStep do
  @moduledoc """
  Шаг пройденного пути: выбор — `option_id`, отметки — `item_ids`, пояснение
  — только экран.
  """

  use Protobuf,
    full_name: "kitsulan.report.v1.ReportFlowStep",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :screen_id, 1, type: :string, json_name: "screenId"
  field :option_id, 2, type: :string, json_name: "optionId"
  field :item_ids, 3, repeated: true, type: :string, json_name: "itemIds"
end

defmodule Kitsulan.Report.V1.SubmitReportRequest do
  use Protobuf,
    full_name: "kitsulan.report.v1.SubmitReportRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :target, 0

  field :message, 1, type: Kitsulan.Report.V1.MessageReportTarget, oneof: 0
  field :user, 2, type: Kitsulan.Report.V1.UserReportTarget, oneof: 0
  field :guild, 3, type: Kitsulan.Report.V1.GuildReportTarget, oneof: 0
  field :revision_hash, 4, type: :string, json_name: "revisionHash"
  field :steps, 5, repeated: true, type: Kitsulan.Report.V1.ReportFlowStep
  field :locale, 6, type: :string
end

defmodule Kitsulan.Report.V1.MessageReportTarget do
  use Protobuf,
    full_name: "kitsulan.report.v1.MessageReportTarget",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
end

defmodule Kitsulan.Report.V1.UserReportTarget do
  use Protobuf,
    full_name: "kitsulan.report.v1.UserReportTarget",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Report.V1.GuildReportTarget do
  use Protobuf,
    full_name: "kitsulan.report.v1.GuildReportTarget",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :invite_code, 2, type: :string, json_name: "inviteCode"
end

defmodule Kitsulan.Report.V1.SubmitReportResponse do
  use Protobuf,
    full_name: "kitsulan.report.v1.SubmitReportResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :report_id, 1, type: :fixed64, json_name: "reportId"
  field :reported_at_ms, 2, type: :int64, json_name: "reportedAtMs"
end
