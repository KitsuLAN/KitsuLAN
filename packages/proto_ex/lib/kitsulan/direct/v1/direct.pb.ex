defmodule Kitsulan.Direct.V1.DirectChannel do
  use Protobuf,
    full_name: "kitsulan.direct.v1.DirectChannel",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :peer_id, 2, type: :fixed64, json_name: "peerId"
  field :can_send, 3, type: :bool, json_name: "canSend"
end

defmodule Kitsulan.Direct.V1.OpenDirectChannelRequest do
  use Protobuf,
    full_name: "kitsulan.direct.v1.OpenDirectChannelRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Direct.V1.OpenDirectChannelResponse do
  use Protobuf,
    full_name: "kitsulan.direct.v1.OpenDirectChannelResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Direct.V1.DirectChannel
  field :state, 2, type: Kitsulan.Message.V1.ChannelState
  field :peer, 3, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Direct.V1.CloseDirectChannelRequest do
  use Protobuf,
    full_name: "kitsulan.direct.v1.CloseDirectChannelRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Direct.V1.CloseDirectChannelResponse do
  use Protobuf,
    full_name: "kitsulan.direct.v1.CloseDirectChannelResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Direct.V1.SetDirectPinRequest do
  use Protobuf,
    full_name: "kitsulan.direct.v1.SetDirectPinRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :pinned, 2, type: :bool
end

defmodule Kitsulan.Direct.V1.SetDirectPinResponse do
  use Protobuf,
    full_name: "kitsulan.direct.v1.SetDirectPinResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Direct.V1.SetDirectCallRegionRequest.Latency do
  use Protobuf,
    full_name: "kitsulan.direct.v1.SetDirectCallRegionRequest.Latency",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :node_id, 1, type: :fixed64, json_name: "nodeId"
  field :rtt_ms, 2, type: :uint32, json_name: "rttMs"
end

defmodule Kitsulan.Direct.V1.SetDirectCallRegionRequest do
  use Protobuf,
    full_name: "kitsulan.direct.v1.SetDirectCallRegionRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :voice_node, 2, type: :fixed64, json_name: "voiceNode"

  field :node_latencies, 3,
    repeated: true,
    type: Kitsulan.Direct.V1.SetDirectCallRegionRequest.Latency,
    json_name: "nodeLatencies"
end

defmodule Kitsulan.Direct.V1.SetDirectCallRegionResponse do
  use Protobuf,
    full_name: "kitsulan.direct.v1.SetDirectCallRegionResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Direct.V1.CheckDirectCallRequest do
  use Protobuf,
    full_name: "kitsulan.direct.v1.CheckDirectCallRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Direct.V1.CheckDirectCallResponse do
  use Protobuf,
    full_name: "kitsulan.direct.v1.CheckDirectCallResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ringable, 1, type: :bool
end

defmodule Kitsulan.Direct.V1.RingDirectCallRequest do
  use Protobuf,
    full_name: "kitsulan.direct.v1.RingDirectCallRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Direct.V1.RingDirectCallResponse do
  use Protobuf,
    full_name: "kitsulan.direct.v1.RingDirectCallResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Direct.V1.StopDirectCallRingingRequest do
  use Protobuf,
    full_name: "kitsulan.direct.v1.StopDirectCallRingingRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :user_ids, 2, repeated: true, type: :fixed64, json_name: "userIds"
end

defmodule Kitsulan.Direct.V1.StopDirectCallRingingResponse do
  use Protobuf,
    full_name: "kitsulan.direct.v1.StopDirectCallRingingResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end
