defmodule KitsulanWeb.Rpc.VoiceService do
  @moduledoc """
  Вызовы `kitsulan.voice.v1.VoiceService`: превью показа экрана (Ш7г) и журнал зашифрованного
  звонка (Ш7д, `Kitsulan.Voice.E2E`).
  """

  use KitsulanWeb.Connect.Service, name: "kitsulan.voice.v1.VoiceService"

  alias Kitsulan.{Error, Voice}
  alias Kitsulan.Voice.V1, as: V1
  alias KitsulanWeb.Rpc.Limits

  rpc "PutStreamPreview", V1.PutStreamPreviewRequest, V1.PutStreamPreviewResponse
  rpc "GetStreamPreview", V1.GetStreamPreviewRequest, V1.GetStreamPreviewResponse
  rpc "GetCallChain", V1.GetCallChainRequest, V1.GetCallChainResponse
  rpc "ApplyCallBlock", V1.ApplyCallBlockRequest, V1.ApplyCallBlockResponse
  rpc "SendCallBroadcast", V1.SendCallBroadcastRequest, V1.SendCallBroadcastResponse

  def put_stream_preview(%V1.PutStreamPreviewRequest{} = r, ctx) do
    with :ok <- Limits.check(:stream_preview, ctx.remote_ip, Integer.to_string(ctx.user.id)),
         {:ok, ref} <- stream(r.stream),
         :ok <- Voice.put_preview(ref, ctx.user.id, r.image) do
      {:ok, %V1.PutStreamPreviewResponse{}}
    end
  end

  def get_stream_preview(%V1.GetStreamPreviewRequest{} = r, ctx) do
    with {:ok, ref} <- stream(r.stream),
         {:ok, {image, at}} <- Voice.preview(ref, ctx.user.id) do
      {:ok, %V1.GetStreamPreviewResponse{image: image, updated_at_ms: at}}
    end
  end

  def get_call_chain(%V1.GetCallChainRequest{} = r, ctx) do
    with {:ok, ref} <- call(r.call),
         {:ok, view} <- Voice.call_chain(ref, ctx.user.id, r.from_height, r.from_broadcast) do
      {:ok, struct(V1.GetCallChainResponse, view)}
    end
  end

  def apply_call_block(%V1.ApplyCallBlockRequest{} = r, ctx) do
    with :ok <- Limits.check(:call_chain, ctx.remote_ip, Integer.to_string(ctx.user.id)),
         {:ok, ref} <- call(r.call),
         :ok <- Voice.apply_call_block(ref, ctx.user.id, r.connection_id, r.block) do
      {:ok, %V1.ApplyCallBlockResponse{}}
    end
  end

  def send_call_broadcast(%V1.SendCallBroadcastRequest{} = r, ctx) do
    with :ok <- Limits.check(:call_chain, ctx.remote_ip, Integer.to_string(ctx.user.id)),
         {:ok, ref} <- call(r.call),
         :ok <- Voice.send_call_broadcast(ref, ctx.user.id, r.connection_id, r.broadcast) do
      {:ok, %V1.SendCallBroadcastResponse{}}
    end
  end

  defp call(%V1.CallRef{channel_id: channel_id} = ref) when channel_id > 0,
    do: {:ok, Map.take(ref, [:guild_id, :channel_id])}

  defp call(_), do: {:error, Error.invalid("call", "нужен канал", reason: :required)}

  defp stream(%V1.StreamRef{channel_id: channel_id, connection_id: connection_id} = ref)
       when channel_id > 0 and connection_id > 0,
       do: {:ok, Map.take(ref, [:guild_id, :channel_id, :connection_id])}

  defp stream(_),
    do: {:error, Error.invalid("stream", "нужны канал и подключение", reason: :required)}
end
