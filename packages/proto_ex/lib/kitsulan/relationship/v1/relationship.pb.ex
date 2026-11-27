defmodule Kitsulan.Relationship.V1.Block do
  @moduledoc """
  Действующая блокировка.
  """

  use Protobuf,
    full_name: "kitsulan.relationship.v1.Block",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :updated_at_ms, 2, type: :int64, json_name: "updatedAtMs"
  field :blocked, 3, type: :bool
end

defmodule Kitsulan.Relationship.V1.SetBlockedRequest do
  use Protobuf,
    full_name: "kitsulan.relationship.v1.SetBlockedRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :blocked, 2, type: :bool
  field :issued_at_ms, 3, type: :int64, json_name: "issuedAtMs"
end

defmodule Kitsulan.Relationship.V1.SetBlockedResponse do
  use Protobuf,
    full_name: "kitsulan.relationship.v1.SetBlockedResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blocked, 1, type: :bool
  field :applied, 2, type: :bool
end
