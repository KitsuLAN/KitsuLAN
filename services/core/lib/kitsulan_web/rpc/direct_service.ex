defmodule KitsulanWeb.Rpc.DirectService do
  @moduledoc "Вызовы `kitsulan.direct.v1.DirectService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.direct.v1.DirectService"

  alias Kitsulan.Direct
  alias Kitsulan.Direct.V1, as: V1
  alias KitsulanWeb.Rpc.Proto

  rpc "CreateDirectGroup", V1.CreateDirectGroupRequest, V1.CreateDirectGroupResponse
  rpc "ChangeDirectGroup", V1.ChangeDirectGroupRequest, V1.ChangeDirectGroupResponse
  rpc "OpenDirectChannel", V1.OpenDirectChannelRequest, V1.OpenDirectChannelResponse
  rpc "CloseDirectChannel", V1.CloseDirectChannelRequest, V1.CloseDirectChannelResponse
  rpc "SetDirectPin", V1.SetDirectPinRequest, V1.SetDirectPinResponse
  rpc "CheckDirectCall", V1.CheckDirectCallRequest, V1.CheckDirectCallResponse
  rpc "RingDirectCall", V1.RingDirectCallRequest, V1.RingDirectCallResponse

  rpc "SetDirectCallRegion", V1.SetDirectCallRegionRequest, V1.SetDirectCallRegionResponse

  rpc "StopDirectCallRinging",
      V1.StopDirectCallRingingRequest,
      V1.StopDirectCallRingingResponse

  def create_direct_group(r, ctx) do
    with {:ok, view} <- Direct.Groups.create(ctx.user.id, r.user_ids),
         do: {:ok, %V1.CreateDirectGroupResponse{group: Proto.direct_group(view)}}
  end

  def change_direct_group(r, ctx) do
    with {:ok, view} <- Direct.Groups.change(ctx.user.id, r.channel_id, r.change),
         do: {:ok, %V1.ChangeDirectGroupResponse{group: Proto.direct_group(view)}}
  end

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

  def close_direct_channel(%V1.CloseDirectChannelRequest{} = r, ctx) do
    with {:ok, :ok} <- Direct.close(ctx.user.id, r.channel_id),
         do: {:ok, %V1.CloseDirectChannelResponse{}}
  end

  def set_direct_pin(%V1.SetDirectPinRequest{} = r, ctx) do
    with :ok <- Direct.set_pin(ctx.user.id, r.channel_id, r.pinned),
         do: {:ok, %V1.SetDirectPinResponse{}}
  end

  # Звонок в личном канале (Р283).
  def check_direct_call(%V1.CheckDirectCallRequest{} = r, ctx) do
    with {:ok, allowed} <- Direct.check_call(r.channel_id, ctx.user.id),
         do: {:ok, %V1.CheckDirectCallResponse{ringable: allowed}}
  end

  def ring_direct_call(%V1.RingDirectCallRequest{} = r, ctx) do
    with {:ok, _} <- Direct.ring(r.channel_id, ctx.user.id, r.user_ids),
         do: {:ok, %V1.RingDirectCallResponse{}}
  end

  def set_direct_call_region(%V1.SetDirectCallRegionRequest{} = r, ctx) do
    with {:ok, _} <-
           Direct.set_call_region(r.channel_id, ctx.user.id, r.voice_node, r.node_latencies),
         do: {:ok, %V1.SetDirectCallRegionResponse{}}
  end

  def stop_direct_call_ringing(%V1.StopDirectCallRingingRequest{} = r, ctx) do
    with {:ok, _} <- Direct.stop_ringing(r.channel_id, ctx.user.id, r.user_ids),
         do: {:ok, %V1.StopDirectCallRingingResponse{}}
  end
end
