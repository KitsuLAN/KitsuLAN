defmodule KitsulanWeb.Rpc.DirectService do
  @moduledoc "Вызовы `kitsulan.direct.v1.DirectService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.direct.v1.DirectService"

  alias Kitsulan.Direct
  alias Kitsulan.Direct.V1, as: V1
  alias KitsulanWeb.Rpc.Proto

  rpc "OpenDirectChannel", V1.OpenDirectChannelRequest, V1.OpenDirectChannelResponse

  def open_direct_channel(%V1.OpenDirectChannelRequest{} = r, ctx) do
    with {:ok, view} <- Direct.open(ctx.user.id, r.user_id) do
      {:ok,
       %V1.OpenDirectChannelResponse{
         channel: Proto.direct_channel(view),
         state: Proto.channel_state(view.state, 0),
         peer: Proto.user(view.peer)
       }}
    end
  end
end
