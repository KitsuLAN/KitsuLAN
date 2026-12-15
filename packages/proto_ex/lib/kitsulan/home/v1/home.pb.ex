defmodule Kitsulan.Home.V1.DirectoryView do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.home.v1.DirectoryView",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :DIRECTORY_VIEW_UNSPECIFIED, 0
  field :DIRECTORY_VIEW_PUBLIC, 1
  field :DIRECTORY_VIEW_OWNED, 2
  field :DIRECTORY_VIEW_PENDING, 3
end

defmodule Kitsulan.Home.V1.DirectoryStatus do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.home.v1.DirectoryStatus",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :DIRECTORY_STATUS_UNSPECIFIED, 0
  field :DIRECTORY_STATUS_PENDING, 1
  field :DIRECTORY_STATUS_APPROVED, 2
  field :DIRECTORY_STATUS_REJECTED, 3
  field :DIRECTORY_STATUS_REMOVED, 4
end

defmodule Kitsulan.Home.V1.HomeState do
  @moduledoc """
  Страница и её версия: подробность отказа `UpdateInstanceHome`.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeState",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :version, 1, type: :uint64
  field :page, 2, type: Kitsulan.Page.V1.Page
end

defmodule Kitsulan.Home.V1.UpdateInstanceHomeRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.UpdateInstanceHomeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :expected_version, 1, type: :uint64, json_name: "expectedVersion"
  field :page, 2, type: Kitsulan.Page.V1.Page
end

defmodule Kitsulan.Home.V1.UpdateInstanceHomeResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.UpdateInstanceHomeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :version, 1, type: :uint64
  field :page, 2, type: Kitsulan.Page.V1.Page
end

defmodule Kitsulan.Home.V1.GetHomeLiveRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.GetHomeLiveRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Home.V1.GetHomeLiveResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.GetHomeLiveResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :cards, 1, repeated: true, type: Kitsulan.Home.V1.HomeCard
  field :refresh_after_ms, 2, type: :uint32, json_name: "refreshAfterMs"
end

defmodule Kitsulan.Home.V1.HomeCard do
  @moduledoc """
  Карточка закреплённого сообщества.
  """

  use Protobuf,
    full_name: "kitsulan.home.v1.HomeCard",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :community, 1, type: Kitsulan.Page.V1.CommunityRef
  field :preview, 2, type: Kitsulan.Guild.V1.GuildPreview
  field :member, 3, type: :bool
  field :joinable, 4, type: :bool
end

defmodule Kitsulan.Home.V1.JoinGuildFromHomeRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.JoinGuildFromHomeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Home.V1.JoinGuildFromHomeResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.JoinGuildFromHomeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
end

defmodule Kitsulan.Home.V1.AckHomeRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.AckHomeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :seen_version, 1, type: :uint64, json_name: "seenVersion"
  field :dismiss_welcome, 2, type: :bool, json_name: "dismissWelcome"
end

defmodule Kitsulan.Home.V1.AckHomeResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.AckHomeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :seen_version, 1, type: :uint64, json_name: "seenVersion"
  field :welcome_dismissed, 2, type: :bool, json_name: "welcomeDismissed"
end

defmodule Kitsulan.Home.V1.DirectoryDetails do
  use Protobuf,
    full_name: "kitsulan.home.v1.DirectoryDetails",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :description, 1, type: :string
  field :category, 2, type: :string
  field :language, 3, type: :string
  field :tags, 4, repeated: true, type: :string
end

defmodule Kitsulan.Home.V1.DirectoryCard do
  use Protobuf,
    full_name: "kitsulan.home.v1.DirectoryCard",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :uint64, json_name: "guildId"
  field :name, 2, type: :string
  field :details, 3, type: Kitsulan.Home.V1.DirectoryDetails
  field :status, 4, type: Kitsulan.Home.V1.DirectoryStatus, enum: true
  field :version, 5, type: :uint64
  field :member, 6, type: :bool
  field :joinable, 7, type: :bool
  field :nsfw, 8, type: :bool
  field :content_warning, 9, type: :bool, json_name: "contentWarning"
  field :warning_text, 10, type: :string, json_name: "warningText"
end

defmodule Kitsulan.Home.V1.ListDirectoryRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.ListDirectoryRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :view, 1, type: Kitsulan.Home.V1.DirectoryView, enum: true
  field :query, 2, type: :string
  field :category, 3, type: :string
  field :language, 4, type: :string
  field :before_id, 5, type: :uint64, json_name: "beforeId"
end

defmodule Kitsulan.Home.V1.ListDirectoryResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.ListDirectoryResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :cards, 1, repeated: true, type: Kitsulan.Home.V1.DirectoryCard
  field :next_before_id, 2, type: :uint64, json_name: "nextBeforeId"
end

defmodule Kitsulan.Home.V1.SubmitDirectoryRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.SubmitDirectoryRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :uint64, json_name: "guildId"
  field :details, 2, type: Kitsulan.Home.V1.DirectoryDetails
  field :version, 3, type: :uint64
end

defmodule Kitsulan.Home.V1.SubmitDirectoryResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.SubmitDirectoryResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Home.V1.WithdrawDirectoryRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.WithdrawDirectoryRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :uint64, json_name: "guildId"
  field :version, 2, type: :uint64
end

defmodule Kitsulan.Home.V1.WithdrawDirectoryResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.WithdrawDirectoryResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Home.V1.ReviewDirectoryRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.ReviewDirectoryRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :uint64, json_name: "guildId"
  field :version, 2, type: :uint64
  field :decision, 3, type: Kitsulan.Home.V1.DirectoryStatus, enum: true
end

defmodule Kitsulan.Home.V1.ReviewDirectoryResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.ReviewDirectoryResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Home.V1.JoinDirectoryRequest do
  use Protobuf,
    full_name: "kitsulan.home.v1.JoinDirectoryRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :uint64, json_name: "guildId"
  field :version, 2, type: :uint64
  field :accept_nsfw, 3, type: :bool, json_name: "acceptNsfw"
  field :accept_content_warning, 4, type: :bool, json_name: "acceptContentWarning"
end

defmodule Kitsulan.Home.V1.JoinDirectoryResponse do
  use Protobuf,
    full_name: "kitsulan.home.v1.JoinDirectoryResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end
