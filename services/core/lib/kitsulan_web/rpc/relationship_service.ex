defmodule KitsulanWeb.Rpc.RelationshipService do
  @moduledoc "Вызовы `kitsulan.relationship.v1.RelationshipService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.relationship.v1.RelationshipService"

  alias Kitsulan.Relationship.V1, as: V1
  alias Kitsulan.Relationships

  rpc "SetBlocked", V1.SetBlockedRequest, V1.SetBlockedResponse

  def set_blocked(%V1.SetBlockedRequest{} = r, ctx) do
    with {:ok, result} <-
           Relationships.set_blocked(ctx.user.id, r.user_id, r.blocked, r.issued_at_ms) do
      {:ok, %V1.SetBlockedResponse{blocked: result.blocked, applied: result.applied}}
    end
  end
end
