defmodule Kitsulan.Voice.V1.StageAction do
  @moduledoc """
  Голос сообщества и звонков в личных (Ш7) — то, что не идёт кадрами шлюза.
  Вход, флаги и выход — кадр `UpdateVoiceState` (`gateway.v1`).
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.voice.v1.StageAction",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :STAGE_ACTION_UNSPECIFIED, 0
  field :STAGE_ACTION_START, 1
  field :STAGE_ACTION_EDIT, 2
  field :STAGE_ACTION_END, 3
  field :STAGE_ACTION_RAISE, 4
  field :STAGE_ACTION_LOWER, 5
  field :STAGE_ACTION_INVITE, 6
  field :STAGE_ACTION_ACCEPT, 7
  field :STAGE_ACTION_AUDIENCE, 8
  field :STAGE_ACTION_PROMOTE_SELF, 9
end

defmodule Kitsulan.Voice.V1.BroadcastAction do
  @moduledoc """
  Временное состояние эфира не входит в историю сообщений или снимки клиента.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.voice.v1.BroadcastAction",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :BROADCAST_ACTION_UNSPECIFIED, 0
  field :BROADCAST_ACTION_VIEW, 1
  field :BROADCAST_ACTION_START, 2
  field :BROADCAST_ACTION_END, 3
  field :BROADCAST_ACTION_JOIN_CHAT, 4
  field :BROADCAST_ACTION_POST, 5
  field :BROADCAST_ACTION_KEEP, 6
  field :BROADCAST_ACTION_EXCLUDE, 7
  field :BROADCAST_ACTION_APPOINT, 8
  field :BROADCAST_ACTION_DISMISS, 9
end

defmodule Kitsulan.Voice.V1.UpdateStageRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.UpdateStageRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :action, 3, type: Kitsulan.Voice.V1.StageAction, enum: true
  field :user_id, 4, type: :fixed64, json_name: "userId"
  field :topic, 5, type: :string
  field :disconnect_all, 6, type: :bool, json_name: "disconnectAll"
end

defmodule Kitsulan.Voice.V1.UpdateStageResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.UpdateStageResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :stage_id, 1, type: :fixed64, json_name: "stageId"
  field :topic, 2, type: :string
end

defmodule Kitsulan.Voice.V1.BroadcastRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.BroadcastRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :action, 3, type: Kitsulan.Voice.V1.BroadcastAction, enum: true
  field :broadcast_id, 4, type: :fixed64, json_name: "broadcastId"
  field :text, 5, type: :string
  field :message_id, 6, type: :fixed64, json_name: "messageId"
  field :user_id, 7, type: :fixed64, json_name: "userId"
  field :revision, 8, type: :fixed64
end

defmodule Kitsulan.Voice.V1.BroadcastLine do
  use Protobuf,
    full_name: "kitsulan.voice.v1.BroadcastLine",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :author, 2, type: :string
  field :text, 3, type: :string
  field :sent_ms, 4, type: :int64, json_name: "sentMs"
  field :saved, 5, type: :bool
  field :user_id, 6, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Voice.V1.BroadcastViewer do
  use Protobuf,
    full_name: "kitsulan.voice.v1.BroadcastViewer",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :name, 2, type: :string
  field :appointed, 3, type: :bool
  field :moderator, 4, type: :bool
end

defmodule Kitsulan.Voice.V1.BroadcastResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.BroadcastResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :broadcast_id, 1, type: :fixed64, json_name: "broadcastId"
  field :topic, 2, type: :string
  field :host_id, 3, type: :fixed64, json_name: "hostId"
  field :return_by_ms, 4, type: :int64, json_name: "returnByMs"
  field :joined_chat, 5, type: :bool, json_name: "joinedChat"
  field :lines, 6, repeated: true, type: Kitsulan.Voice.V1.BroadcastLine
  field :revision, 7, type: :fixed64
  field :unchanged, 8, type: :bool
  field :moderator, 9, type: :bool
  field :viewers, 10, repeated: true, type: Kitsulan.Voice.V1.BroadcastViewer
  field :append_from_id, 11, type: :fixed64, json_name: "appendFromId"
end

defmodule Kitsulan.Voice.V1.StreamRef do
  @moduledoc """
  Показ экрана: подключение показывающего в голосовом канале или звонке.
  """

  use Protobuf,
    full_name: "kitsulan.voice.v1.StreamRef",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :connection_id, 3, type: :fixed64, json_name: "connectionId"
end

defmodule Kitsulan.Voice.V1.PutStreamPreviewRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.PutStreamPreviewRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :stream, 1, type: Kitsulan.Voice.V1.StreamRef
  field :image, 2, type: :bytes
  field :encrypted_image, 3, type: :bytes, json_name: "encryptedImage"
  field :clear, 4, type: :bool
  field :epoch, 5, type: :int64
end

defmodule Kitsulan.Voice.V1.PutStreamPreviewResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.PutStreamPreviewResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Voice.V1.GetStreamPreviewRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetStreamPreviewRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :stream, 1, type: Kitsulan.Voice.V1.StreamRef
  field :viewer_connection_id, 2, type: :fixed64, json_name: "viewerConnectionId"
end

defmodule Kitsulan.Voice.V1.GetStreamPreviewResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetStreamPreviewResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :image, 1, type: :bytes
  field :updated_at_ms, 2, type: :int64, json_name: "updatedAtMs"
  field :encrypted_image, 3, type: :bytes, json_name: "encryptedImage"
  field :epoch, 4, type: :int64
end

defmodule Kitsulan.Voice.V1.CallRef do
  @moduledoc """
  Звонок: голосовой канал сообщества или личный канал.
  """

  use Protobuf,
    full_name: "kitsulan.voice.v1.CallRef",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Voice.V1.GetCallChainRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetCallChainRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :call, 1, type: Kitsulan.Voice.V1.CallRef
  field :from_height, 2, type: :int64, json_name: "fromHeight"
  field :from_broadcast, 3, type: :int64, json_name: "fromBroadcast"
end

defmodule Kitsulan.Voice.V1.GetCallChainResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetCallChainResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :e2ee, 1, type: :bool
  field :last_height, 2, type: :int64, json_name: "lastHeight"
  field :blocks, 3, repeated: true, type: :bytes
  field :height, 4, type: :int64
  field :broadcasts, 5, repeated: true, type: :bytes
  field :broadcast_offset, 6, type: :int64, json_name: "broadcastOffset"
  field :departed, 7, repeated: true, type: :fixed64
end

defmodule Kitsulan.Voice.V1.ApplyCallBlockRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.ApplyCallBlockRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :call, 1, type: Kitsulan.Voice.V1.CallRef
  field :block, 2, type: :bytes
  field :connection_id, 3, type: :fixed64, json_name: "connectionId"
end

defmodule Kitsulan.Voice.V1.ApplyCallBlockResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.ApplyCallBlockResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Voice.V1.SendCallBroadcastRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.SendCallBroadcastRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :call, 1, type: Kitsulan.Voice.V1.CallRef
  field :broadcast, 2, type: :bytes
  field :connection_id, 3, type: :fixed64, json_name: "connectionId"
end

defmodule Kitsulan.Voice.V1.SendCallBroadcastResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.SendCallBroadcastResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Voice.V1.EntranceSound do
  @moduledoc """
  Библиотека принадлежит текущему аккаунту. К другим участникам уходит только событие входа.
  """

  use Protobuf,
    full_name: "kitsulan.voice.v1.EntranceSound",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :name, 2, type: :string
  field :hash, 3, type: :string
  field :duration_ms, 4, type: :uint32, json_name: "durationMs"
  field :size_bytes, 5, type: :uint32, json_name: "sizeBytes"
  field :created_at_ms, 6, type: :int64, json_name: "createdAtMs"
end

defmodule Kitsulan.Voice.V1.EntranceSelection do
  use Protobuf,
    full_name: "kitsulan.voice.v1.EntranceSelection",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :scope_id, 1, type: :string, json_name: "scopeId"
  field :sound_id, 2, type: :fixed64, json_name: "soundId"
end

defmodule Kitsulan.Voice.V1.ListEntranceSoundsRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.ListEntranceSoundsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Voice.V1.ListEntranceSoundsResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.ListEntranceSoundsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sounds, 1, repeated: true, type: Kitsulan.Voice.V1.EntranceSound
  field :selections, 2, repeated: true, type: Kitsulan.Voice.V1.EntranceSelection
end

defmodule Kitsulan.Voice.V1.UploadEntranceSoundRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.UploadEntranceSoundRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :name, 1, type: :string
  field :wav, 2, type: :bytes
end

defmodule Kitsulan.Voice.V1.UploadEntranceSoundResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.UploadEntranceSoundResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sound, 1, type: Kitsulan.Voice.V1.EntranceSound
end

defmodule Kitsulan.Voice.V1.RenameEntranceSoundRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.RenameEntranceSoundRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sound_id, 1, type: :fixed64, json_name: "soundId"
  field :name, 2, type: :string
end

defmodule Kitsulan.Voice.V1.RenameEntranceSoundResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.RenameEntranceSoundResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sound, 1, type: Kitsulan.Voice.V1.EntranceSound
end

defmodule Kitsulan.Voice.V1.DeleteEntranceSoundRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.DeleteEntranceSoundRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sound_id, 1, type: :fixed64, json_name: "soundId"
end

defmodule Kitsulan.Voice.V1.DeleteEntranceSoundResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.DeleteEntranceSoundResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Voice.V1.SelectEntranceSoundRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.SelectEntranceSoundRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :scope_id, 1, type: :string, json_name: "scopeId"
  field :sound_id, 2, type: :fixed64, json_name: "soundId"
end

defmodule Kitsulan.Voice.V1.SelectEntranceSoundResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.SelectEntranceSoundResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Voice.V1.GetEntranceAudioRequest do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetEntranceAudioRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sound_id, 1, type: :fixed64, json_name: "soundId"
  field :ticket, 2, type: :string
end

defmodule Kitsulan.Voice.V1.GetEntranceAudioResponse do
  use Protobuf,
    full_name: "kitsulan.voice.v1.GetEntranceAudioResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :wav, 1, type: :bytes
end
