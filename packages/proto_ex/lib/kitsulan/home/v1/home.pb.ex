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
