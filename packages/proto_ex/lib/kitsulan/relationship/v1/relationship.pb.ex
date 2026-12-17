defmodule Kitsulan.Relationship.V1.FriendshipState do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.relationship.v1.FriendshipState",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :FRIENDSHIP_STATE_UNSPECIFIED, 0
  field :FRIENDSHIP_STATE_FRIEND, 1
  field :FRIENDSHIP_STATE_INCOMING, 2
  field :FRIENDSHIP_STATE_OUTGOING, 3
end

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

defmodule Kitsulan.Relationship.V1.Friendship do
  use Protobuf,
    full_name: "kitsulan.relationship.v1.Friendship",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :state, 2, type: Kitsulan.Relationship.V1.FriendshipState, enum: true
  field :since_ms, 3, type: :int64, json_name: "sinceMs"
  field :nickname, 4, type: :string

  field :share_voice_activity, 6,
    proto3_optional: true,
    type: :bool,
    json_name: "shareVoiceActivity"

  field :friend_shares_voice_activity, 7, type: :bool, json_name: "friendSharesVoiceActivity"
  field :user, 5, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Relationship.V1.ChangeFriendshipRequest do
  use Protobuf,
    full_name: "kitsulan.relationship.v1.ChangeFriendshipRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :target, 0

  oneof :action, 1

  field :user_id, 1, type: :fixed64, json_name: "userId", oneof: 0
  field :username, 2, type: :string, oneof: 0
  field :share_voice_activity, 7, type: :bool, json_name: "shareVoiceActivity", oneof: 1
  field :inherit_voice_activity, 8, type: :bool, json_name: "inheritVoiceActivity", oneof: 1
  field :request, 3, type: :bool, oneof: 1
  field :accept, 4, type: :bool, oneof: 1
  field :remove, 5, type: :bool, oneof: 1
  field :nickname, 6, type: :string, oneof: 1
end

defmodule Kitsulan.Relationship.V1.ChangeFriendshipResponse do
  use Protobuf,
    full_name: "kitsulan.relationship.v1.ChangeFriendshipResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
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
