defmodule Kitsulan.Voice.V1.StreamRef do
  @moduledoc """
  Показ экрана: подключение показывающего в голосовом канале или звонке.
  """

  use Protobuf,
    full_name: "kitsulan.voice.v1.StreamRef",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :connection_id, 3, type: :fixed64, json_name: "connectionId"
end

defmodule Kitsulan.Voice.V1.PutStreamPreviewRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.PutStreamPreviewRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :stream, 1, type: Kitsulan.Voice.V1.StreamRef
  field :image, 2, type: :bytes
end

defmodule Kitsulan.Voice.V1.PutStreamPreviewResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.PutStreamPreviewResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Voice.V1.GetStreamPreviewRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetStreamPreviewRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :stream, 1, type: Kitsulan.Voice.V1.StreamRef
end

defmodule Kitsulan.Voice.V1.GetStreamPreviewResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetStreamPreviewResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :image, 1, type: :bytes
  field :updated_at_ms, 2, type: :int64, json_name: "updatedAtMs"
end
