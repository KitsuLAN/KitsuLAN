defmodule Kitsulan.Release.V1.RequestReleaseUploadRequest do
  use Protobuf,
    full_name: "kitsulan.release.v1.RequestReleaseUploadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :size_bytes, 2, type: :uint64, json_name: "sizeBytes"
  field :check_hashes, 3, type: :bytes, json_name: "checkHashes"
end

defmodule Kitsulan.Release.V1.RequestReleaseUploadResponse do
  use Protobuf,
    full_name: "kitsulan.release.v1.RequestReleaseUploadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :upload_url, 1, type: :string, json_name: "uploadUrl"
  field :passport, 2, type: :string
  field :max_bytes, 3, type: :uint64, json_name: "maxBytes"
  field :expires_at_ms, 4, type: :int64, json_name: "expiresAtMs"
  field :presence, 5, type: :bytes
  field :batch_limit, 6, type: :uint32, json_name: "batchLimit"
end

defmodule Kitsulan.Release.V1.ReleaseFile do
  @moduledoc """
  Файл версии: куда он ляжет у скачавшего и что в нём.
  """

  use Protobuf,
    full_name: "kitsulan.release.v1.ReleaseFile",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :path, 1, type: :string
  field :blake3, 2, type: :bytes
end

defmodule Kitsulan.Release.V1.PublishReleaseRequest do
  use Protobuf,
    full_name: "kitsulan.release.v1.PublishReleaseRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :name, 2, type: :string
  field :version, 3, type: :string
  field :notes, 4, type: :string
  field :files, 5, repeated: true, type: Kitsulan.Release.V1.ReleaseFile
end

defmodule Kitsulan.Release.V1.PublishReleaseResponse do
  use Protobuf,
    full_name: "kitsulan.release.v1.PublishReleaseResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message, 1, type: Kitsulan.Message.V1.Message
  field :pts, 2, type: :uint64
end

defmodule Kitsulan.Release.V1.WithdrawReleaseRequest do
  use Protobuf,
    full_name: "kitsulan.release.v1.WithdrawReleaseRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :name, 2, type: :string
end

defmodule Kitsulan.Release.V1.WithdrawReleaseResponse do
  use Protobuf,
    full_name: "kitsulan.release.v1.WithdrawReleaseResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
end

defmodule Kitsulan.Release.V1.GetReleaseSourcesRequest do
  use Protobuf,
    full_name: "kitsulan.release.v1.GetReleaseSourcesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Release.V1.GetReleaseSourcesResponse do
  use Protobuf,
    full_name: "kitsulan.release.v1.GetReleaseSourcesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :instance, 1, type: :string
  field :mirrors, 2, repeated: true, type: :string
end

defmodule Kitsulan.Release.V1.SetReleaseSourcesRequest do
  use Protobuf,
    full_name: "kitsulan.release.v1.SetReleaseSourcesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :mirrors, 2, repeated: true, type: :string
end

defmodule Kitsulan.Release.V1.SetReleaseSourcesResponse do
  use Protobuf,
    full_name: "kitsulan.release.v1.SetReleaseSourcesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :mirrors, 1, repeated: true, type: :string
end
