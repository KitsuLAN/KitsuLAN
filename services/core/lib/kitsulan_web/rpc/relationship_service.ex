defmodule KitsulanWeb.Rpc.RelationshipService do
  @moduledoc "Вызовы `kitsulan.relationship.v1.RelationshipService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.relationship.v1.RelationshipService"

  alias Kitsulan.Relationship.V1, as: V1
  alias Kitsulan.Relationships

  rpc "ChangeFriendship", V1.ChangeFriendshipRequest, V1.ChangeFriendshipResponse,
    idempotency_key: true

  rpc "SetBlocked", V1.SetBlockedRequest, V1.SetBlockedResponse

  def change_friendship(r, ctx) do
    with :ok <- Relationships.Friends.change(ctx.user.id, r.target, r.action),
         do: {:ok, %V1.ChangeFriendshipResponse{}}
  end

  def set_blocked(%V1.SetBlockedRequest{} = r, ctx) do
    with {:ok, result} <-
           Relationships.set_blocked(ctx.user.id, r.user_id, r.blocked, r.issued_at_ms) do
      {:ok, %V1.SetBlockedResponse{blocked: result.blocked, applied: result.applied}}
    end
  end
end
