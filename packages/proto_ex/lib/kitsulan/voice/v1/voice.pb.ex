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

defmodule Kitsulan.Voice.V1.CallRef do
  @moduledoc """
  Звонок: голосовой канал сообщества или личный канал.
  """

  use Protobuf,
    full_name: "kitsulan.voice.v1.CallRef",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Voice.V1.GetCallChainRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetCallChainRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :call, 1, type: Kitsulan.Voice.V1.CallRef
  field :from_height, 2, type: :int64, json_name: "fromHeight"
  field :from_broadcast, 3, type: :int64, json_name: "fromBroadcast"
end

defmodule Kitsulan.Voice.V1.GetCallChainResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetCallChainResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :e2ee, 1, type: :bool
  field :last_height, 2, type: :int64, json_name: "lastHeight"
  field :blocks, 3, repeated: true, type: :bytes
  field :height, 4, type: :int64
  field :broadcasts, 5, repeated: true, type: :bytes
  field :broadcast_offset, 6, type: :int64, json_name: "broadcastOffset"
  field :departed, 7, repeated: true, type: :fixed64
end

defmodule Kitsulan.Voice.V1.ApplyCallBlockRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.ApplyCallBlockRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :call, 1, type: Kitsulan.Voice.V1.CallRef
  field :block, 2, type: :bytes
  field :connection_id, 3, type: :fixed64, json_name: "connectionId"
end

defmodule Kitsulan.Voice.V1.ApplyCallBlockResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.ApplyCallBlockResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Voice.V1.SendCallBroadcastRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.SendCallBroadcastRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :call, 1, type: Kitsulan.Voice.V1.CallRef
  field :broadcast, 2, type: :bytes
  field :connection_id, 3, type: :fixed64, json_name: "connectionId"
end

defmodule Kitsulan.Voice.V1.SendCallBroadcastResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.SendCallBroadcastResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end
