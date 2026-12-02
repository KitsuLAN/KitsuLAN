defmodule KitsulanWeb.Rpc.VoiceService do
  @moduledoc "Вызовы `kitsulan.voice.v1.VoiceService` — превью показа экрана (Ш7г)."

  use KitsulanWeb.Connect.Service, name: "kitsulan.voice.v1.VoiceService"

  alias Kitsulan.{Error, Voice}
  alias Kitsulan.Voice.V1, as: V1
  alias KitsulanWeb.Rpc.Limits

  rpc "PutStreamPreview", V1.PutStreamPreviewRequest, V1.PutStreamPreviewResponse
  rpc "GetStreamPreview", V1.GetStreamPreviewRequest, V1.GetStreamPreviewResponse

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

  defp stream(%V1.StreamRef{channel_id: channel_id, connection_id: connection_id} = ref)
       when channel_id > 0 and connection_id > 0,
       do: {:ok, Map.take(ref, [:guild_id, :channel_id, :connection_id])}

  defp stream(_),
    do: {:error, Error.invalid("stream", "нужны канал и подключение", reason: :required)}
end
