defmodule KitsulanWeb.Rpc.VoiceService do
  @moduledoc """
  Вызовы `kitsulan.voice.v1.VoiceService`: превью показа экрана (Ш7г), персональные звуки входа (Р395) и журнал зашифрованного
  звонка (Ш7д, `Kitsulan.Voice.E2E`).
  """

  use KitsulanWeb.Connect.Service, name: "kitsulan.voice.v1.VoiceService"

  alias Kitsulan.{Error, Voice}
  alias Kitsulan.Voice.V1, as: V1
  alias KitsulanWeb.Rpc.Limits

  rpc "Broadcast", V1.BroadcastRequest, V1.BroadcastResponse, limit: :none
  rpc "UpdateStage", V1.UpdateStageRequest, V1.UpdateStageResponse
  rpc "PutStreamPreview", V1.PutStreamPreviewRequest, V1.PutStreamPreviewResponse
  rpc "GetStreamPreview", V1.GetStreamPreviewRequest, V1.GetStreamPreviewResponse
  rpc "GetCallChain", V1.GetCallChainRequest, V1.GetCallChainResponse
  rpc "ApplyCallBlock", V1.ApplyCallBlockRequest, V1.ApplyCallBlockResponse
  rpc "SendCallBroadcast", V1.SendCallBroadcastRequest, V1.SendCallBroadcastResponse

  rpc "ListEntranceSounds", V1.ListEntranceSoundsRequest, V1.ListEntranceSoundsResponse
  rpc "UploadEntranceSound", V1.UploadEntranceSoundRequest, V1.UploadEntranceSoundResponse
  rpc "RenameEntranceSound", V1.RenameEntranceSoundRequest, V1.RenameEntranceSoundResponse
  rpc "DeleteEntranceSound", V1.DeleteEntranceSoundRequest, V1.DeleteEntranceSoundResponse
  rpc "SelectEntranceSound", V1.SelectEntranceSoundRequest, V1.SelectEntranceSoundResponse
  rpc "GetEntranceAudio", V1.GetEntranceAudioRequest, V1.GetEntranceAudioResponse

  alias Kitsulan.Voice.EntranceSounds

  def broadcast(r, ctx) do
    check =
      case r.action do
        :BROADCAST_ACTION_VIEW ->
          Limits.check(:broadcast_view, ctx.remote_ip, Integer.to_string(ctx.user.id))

        :BROADCAST_ACTION_POST ->
          Limits.command(:messages, ctx.user.id)

        _ ->
          Limits.command(:changes, ctx.user.id)
      end

    with :ok <- check,
         do:
           Kitsulan.Guilds.Server.run(
             r.guild_id,
             {Kitsulan.Guilds.Broadcast, :run, [ctx.user.id, r]}
           )
  end

  def update_stage(r, ctx) do
    with {:ok, result} <-
           Kitsulan.Guilds.Server.run(
             r.guild_id,
             {Kitsulan.Guilds.Stage, :update, [ctx.user.id, r]}
           ),
         do: {:ok, struct!(V1.UpdateStageResponse, result)}
  end

  def list_entrance_sounds(_, ctx) do
    {sounds, selections} = EntranceSounds.list(ctx.user.id)

    {:ok,
     %V1.ListEntranceSoundsResponse{
       sounds: Enum.map(sounds, &struct!(V1.EntranceSound, &1)),
       selections: Enum.map(selections, &struct!(V1.EntranceSelection, &1))
     }}
  end

  def upload_entrance_sound(r, ctx) do
    with {:ok, sound} <- EntranceSounds.upload(ctx.user.id, r.name, r.wav),
         do: {:ok, %V1.UploadEntranceSoundResponse{sound: struct!(V1.EntranceSound, sound)}}
  end

  def rename_entrance_sound(r, ctx) do
    with {:ok, sound} <- EntranceSounds.rename(ctx.user.id, r.sound_id, r.name),
         do: {:ok, %V1.RenameEntranceSoundResponse{sound: struct!(V1.EntranceSound, sound)}}
  end

  def delete_entrance_sound(r, ctx) do
    with {:ok, _} <- EntranceSounds.delete(ctx.user.id, r.sound_id),
         do: {:ok, %V1.DeleteEntranceSoundResponse{}}
  end

  def select_entrance_sound(r, ctx) do
    with {:ok, _} <- EntranceSounds.choose(ctx.user.id, r.scope_id, r.sound_id),
         do: {:ok, %V1.SelectEntranceSoundResponse{}}
  end

  def get_entrance_audio(r, ctx) do
    with {:ok, wav} <- EntranceSounds.audio(ctx.user.id, r.sound_id, r.ticket),
         do: {:ok, %V1.GetEntranceAudioResponse{wav: wav}}
  end

  def put_stream_preview(%V1.PutStreamPreviewRequest{} = r, ctx) do
    with :ok <- Limits.check(:stream_preview, ctx.remote_ip, Integer.to_string(ctx.user.id)),
         {:ok, ref} <- stream(r.stream),
         :ok <-
           Voice.put_preview(
             ref,
             ctx.user.id,
             Map.take(r, [:image, :encrypted_image, :clear, :epoch])
           ) do
      {:ok, %V1.PutStreamPreviewResponse{}}
    end
  end

  def get_stream_preview(%V1.GetStreamPreviewRequest{} = r, ctx) do
    with {:ok, ref} <- stream(r.stream),
         {:ok, frame} <- Voice.preview(ref, ctx.user.id, r.viewer_connection_id) do
      {:ok, struct(V1.GetStreamPreviewResponse, frame)}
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
