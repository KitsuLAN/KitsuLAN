defmodule Kitsulan.Gateway.V1.CloseCode do
  @moduledoc """
  Код закрытия WebSocket, который шлёт сервер.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.gateway.v1.CloseCode",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :CLOSE_CODE_UNSPECIFIED, 0
  field :CLOSE_CODE_UNKNOWN_ERROR, 4000
  field :CLOSE_CODE_DECODE_ERROR, 4001
  field :CLOSE_CODE_NOT_AUTHENTICATED, 4002
  field :CLOSE_CODE_AUTHENTICATION_FAILED, 4003
  field :CLOSE_CODE_ALREADY_AUTHENTICATED, 4004
  field :CLOSE_CODE_INVALID_SEQ, 4005
  field :CLOSE_CODE_RATE_LIMITED, 4006
  field :CLOSE_CODE_SESSION_TIMED_OUT, 4007
  field :CLOSE_CODE_UNSUPPORTED_PROTOCOL, 4008
  field :CLOSE_CODE_SESSION_REVOKED, 4009
  field :CLOSE_CODE_TOO_MANY_CONNECTIONS, 4010
end

defmodule Kitsulan.Gateway.V1.PresenceStatus do
  @moduledoc """
  Состояние присутствия.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.gateway.v1.PresenceStatus",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :PRESENCE_STATUS_UNSPECIFIED, 0
  field :PRESENCE_STATUS_ONLINE, 1
  field :PRESENCE_STATUS_IDLE, 2
  field :PRESENCE_STATUS_DO_NOT_DISTURB, 3
  field :PRESENCE_STATUS_OFFLINE, 4
end

defmodule Kitsulan.Gateway.V1.MemberListGroupKind do
  @moduledoc """
  Группа списка участников.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.gateway.v1.MemberListGroupKind",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :MEMBER_LIST_GROUP_KIND_UNSPECIFIED, 0
  field :MEMBER_LIST_GROUP_KIND_ROLE, 1
  field :MEMBER_LIST_GROUP_KIND_ONLINE, 2
  field :MEMBER_LIST_GROUP_KIND_OFFLINE, 3
end

defmodule Kitsulan.Gateway.V1.VoiceRejectReason do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.gateway.v1.VoiceRejectReason",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :VOICE_REJECT_REASON_UNSPECIFIED, 0
  field :VOICE_REJECT_REASON_PERMISSION_DENIED, 1
  field :VOICE_REJECT_REASON_CHANNEL_FULL, 2
  field :VOICE_REJECT_REASON_INSTANCE_FULL, 3
  field :VOICE_REJECT_REASON_UNAVAILABLE, 4
  field :VOICE_REJECT_REASON_E2E_REQUIRED, 5
  field :VOICE_REJECT_REASON_E2E_STALE, 6
  field :VOICE_REJECT_REASON_CONNECTION_LIMIT, 7
end

defmodule Kitsulan.Gateway.V1.StreamKind do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.gateway.v1.StreamKind",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :STREAM_KIND_UNSPECIFIED, 0
  field :STREAM_KIND_ACCOUNT, 1
  field :STREAM_KIND_GUILD, 2
end

defmodule Kitsulan.Gateway.V1.ClientFrame do
  @moduledoc """
  Кадр от клиента.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ClientFrame",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :kind, 0

  field :sync, 1, type: Kitsulan.Gateway.V1.Sync, oneof: 0
  field :resume, 2, type: Kitsulan.Gateway.V1.Resume, oneof: 0
  field :heartbeat, 3, type: Kitsulan.Gateway.V1.Heartbeat, oneof: 0

  field :update_presence, 4,
    type: Kitsulan.Gateway.V1.UpdatePresence,
    json_name: "updatePresence",
    oneof: 0

  field :start_typing, 5,
    type: Kitsulan.Gateway.V1.StartTyping,
    json_name: "startTyping",
    oneof: 0

  field :request_members, 6,
    type: Kitsulan.Gateway.V1.RequestMembers,
    json_name: "requestMembers",
    oneof: 0

  field :watch_presence, 7,
    type: Kitsulan.Gateway.V1.WatchPresence,
    json_name: "watchPresence",
    oneof: 0

  field :subscribe_member_list, 8,
    type: Kitsulan.Gateway.V1.SubscribeMemberList,
    json_name: "subscribeMemberList",
    oneof: 0

  field :mutation, 9, type: Kitsulan.Gateway.V1.Mutation, oneof: 0

  field :update_voice_state, 10,
    type: Kitsulan.Gateway.V1.UpdateVoiceState,
    json_name: "updateVoiceState",
    oneof: 0

  field :subscribe_threads, 11,
    type: Kitsulan.Gateway.V1.SubscribeThreads,
    json_name: "subscribeThreads",
    oneof: 0

  field :focus, 12, type: Kitsulan.Gateway.V1.Focus, oneof: 0
end

defmodule Kitsulan.Gateway.V1.ServerFrame do
  @moduledoc """
  Кадр от сервера.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ServerFrame",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :kind, 0

  field :seq, 1, type: :uint64
  field :hello, 2, type: Kitsulan.Gateway.V1.Hello, oneof: 0

  field :heartbeat_ack, 3,
    type: Kitsulan.Gateway.V1.HeartbeatAck,
    json_name: "heartbeatAck",
    oneof: 0

  field :synced, 4, type: Kitsulan.Gateway.V1.Synced, oneof: 0
  field :resumed, 5, type: Kitsulan.Gateway.V1.Resumed, oneof: 0

  field :invalid_session, 6,
    type: Kitsulan.Gateway.V1.InvalidSession,
    json_name: "invalidSession",
    oneof: 0

  field :reconnect, 7, type: Kitsulan.Gateway.V1.Reconnect, oneof: 0
  field :event, 8, type: Kitsulan.Gateway.V1.Event, oneof: 0

  field :rate_limited, 9,
    type: Kitsulan.Gateway.V1.RateLimited,
    json_name: "rateLimited",
    oneof: 0

  field :mutation_result, 10,
    type: Kitsulan.Gateway.V1.MutationResult,
    json_name: "mutationResult",
    oneof: 0
end

defmodule Kitsulan.Gateway.V1.Presence do
  @moduledoc """
  Присутствие пользователя: одно на пользователя, не на гильдию (Р21).
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.Presence",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :status, 2, type: Kitsulan.Gateway.V1.PresenceStatus, enum: true
  field :mobile, 3, type: :bool
  field :custom_status, 4, type: Kitsulan.Settings.V1.CustomStatus, json_name: "customStatus"
end

defmodule Kitsulan.Gateway.V1.Sync do
  @moduledoc """
  Новая сессия (Ш5.3б, Р80, Р106): клиент говорит, до каких версий потоков
  он уже всё применил, и получает разницу (`Synced`), а не снимок мира.
  Без локальной базы — нули: тогда приходит всё.
  --- Кадры клиента ---
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.Sync",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :token, 1, type: :string
  field :client, 2, type: Kitsulan.Common.V1.ClientInfo
  field :protocol_version, 3, type: :uint32, json_name: "protocolVersion"
  field :status, 4, type: Kitsulan.Gateway.V1.PresenceStatus, enum: true
  field :account_version, 5, type: :uint64, json_name: "accountVersion"
  field :guilds, 6, repeated: true, type: Kitsulan.Gateway.V1.GuildVersion
  field :instance_version, 7, type: :uint64, json_name: "instanceVersion"
  field :passive, 8, type: :bool
end

defmodule Kitsulan.Gateway.V1.Focus do
  @moduledoc """
  Режим и фокус (Р367): каждый кадр заменяет прежний, режим переключается без переподключения.

  В пассивном режиме сообщения, правки, удаления, реакции и закрепы каналов вне фокуса не приходят —
  канал попадает в `ChannelHeads`. Целиком, как в обычном режиме, приходят: личные каналы; сообщения с
  упоминанием получателя, любой роли или @everyone; каналы, где «все сообщения» выбраны явно (Р373:
  первый явный уровень в цепочке ветка → канал → категория → сообщество → умолчание сообщества).
  «Печатает…» — только каналов в фокусе. Присутствие — только тех, за кем клиент следит
  (`WatchPresence`), и собеседников личных каналов. Счётчики и голос — открытого сообщества и того, где
  голос самого получателя; при смене сообщества — текущие. Старое ядро кадр пропускает.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.Focus",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :passive, 1, type: :bool
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :channel_ids, 3, repeated: true, type: :fixed64, json_name: "channelIds"
end

defmodule Kitsulan.Gateway.V1.GuildVersion do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildVersion",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :version, 2, type: :uint64
  field :lobby_version, 3, type: :uint64, json_name: "lobbyVersion"
end

defmodule Kitsulan.Gateway.V1.Resume do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.Resume",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :token, 1, type: :string
  field :session_id, 2, type: :bytes, json_name: "sessionId"
  field :last_seq, 3, type: :uint64, json_name: "lastSeq"
end

defmodule Kitsulan.Gateway.V1.Heartbeat do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.Heartbeat",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :last_seq, 1, type: :uint64, json_name: "lastSeq"
end

defmodule Kitsulan.Gateway.V1.UpdatePresence do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.UpdatePresence",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :status, 1, type: Kitsulan.Gateway.V1.PresenceStatus, enum: true
end

defmodule Kitsulan.Gateway.V1.StartTyping do
  @moduledoc """
  «Печатает…». Клиент повторяет, пока пользователь пишет, но не чаще
  `TypingStarted.ttl_ms` / 2. Лишние кадры сервер отбрасывает.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.StartTyping",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Gateway.V1.RequestMembers do
  @moduledoc """
  Участники гильдии со статусами — для списка участников и упоминаний.
  Ответ — события `MembersChunk` с тем же `nonce`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.RequestMembers",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :query, 2, type: :string
  field :limit, 3, type: :uint32
  field :nonce, 4, type: :fixed64
  field :user_ids, 5, repeated: true, type: :fixed64, json_name: "userIds"
end

defmodule Kitsulan.Gateway.V1.WatchPresence do
  @moduledoc """
  За чьим присутствием следить в гильдии больше
  `InstanceLimits.presence_full_guild_limit`: обычно это видимые строки
  списка участников. Каждый кадр заменяет предыдущий набор этой гильдии;
  пустой — перестать следить.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.WatchPresence",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :user_ids, 2, repeated: true, type: :fixed64, json_name: "userIds"
end

defmodule Kitsulan.Gateway.V1.RowRange do
  @moduledoc """
  Строки списка участников с `start` по `end` включительно; в диапазоне до
  100 строк. Строка — заголовок группы или участник.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.RowRange",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :start, 1, type: :uint32
  field :end, 2, type: :uint32
end

defmodule Kitsulan.Gateway.V1.SubscribeMemberList do
  @moduledoc """
  Подписка на список участников канала (Р76): ответ и изменения приходят
  событием `MemberListUpdate`. Каждый кадр заменяет прежнюю подписку этой
  гильдии; пустые `ranges` — отписаться. До трёх диапазонов. Ядро клиента
  повторяет подписку после `Synced` и `Resumed`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.SubscribeMemberList",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :ranges, 3, repeated: true, type: Kitsulan.Gateway.V1.RowRange
  field :row_ops, 4, type: :bool, json_name: "rowOps"
end

defmodule Kitsulan.Gateway.V1.SubscribeThreads do
  @moduledoc """
  Подписка на ветки сообщества (Р360), как у Fluxer. `active` — сессия видит
  все активные ветки сообщества, которые видит человек: ответ —
  `ThreadListSync`, дальше — их события и сообщения; без подписки — только
  ветки, где человек участник. `member_list_thread_ids` — до 10 веток, чей
  список участников нужен: ответ и изменения — `ThreadMemberList`. Каждый кадр
  заменяет прежнюю подписку этой гильдии; `active` = false и пустой список —
  отписаться. Ядро клиента повторяет подписку после `Synced` и `Resumed`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.SubscribeThreads",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :active, 2, type: :bool

  field :member_list_thread_ids, 3,
    repeated: true,
    type: :fixed64,
    json_name: "memberListThreadIds"
end

defmodule Kitsulan.Gateway.V1.UpdateVoiceState do
  @moduledoc """
  Голос (Ш7): войти в голосовой канал, выйти или поменять свои флаги.

  Вход — `channel_id` голосового канала и `connection_id` = 0: ядро проверяет
  права и пределы и отвечает этой сессии `VoiceServerUpdated` (токен LiveKit)
  или `VoiceRejected`. Остальным человек виден (`VoiceStateUpdated`), когда
  LiveKit подтвердит, что он вошёл. Подключений у человека может быть
  несколько — с разных устройств и в разных звонках (Р369, как у Fluxer); в
  одном канале — до `guild.v1.Channel.voice_connection_limit`, в личном — до
  5. Новое подключение прежних не выбивает: «переключиться на это
  устройство» — выход прежних по их номерам.

  Флаги — тот же кадр с тем же каналом и `connection_id`; выход —
  `channel_id` = 0 с номером подключения (0 — подключения этой сессии).
  Флаги и выход годятся и для другого своего устройства: ядро проверяет
  только, что подключение того же человека. Кадр с чужим или устаревшим
  `connection_id` ядро отбрасывает.

  Звонок в личном канале (Р283) — тот же кадр с `guild_id` = 0 и id личного
  канала: войти может участник канала, которому можно писать собеседнику
  (`DirectChannel.can_send`, Р285).

  Зашифрованный звонок (Ш7д, Р324–Р327; голосовой канал с `Channel.e2ee`,
  звонок в личном — всегда): участник журнала звонка — подключение, его id в
  журнале — `connection_id` (Р369). Вход — в два шага: кадр входа без блока —
  ядро держит место за подключением 30 с и отвечает `VoiceConnectionReserved`;
  затем тот же кадр с этим `connection_id` и блоком журнала (`e2e_block`).
  Ядро проверяет блок и вписывает его в журнал до токена LiveKit; неверный
  блок — `VOICE_REJECT_REASON_E2E_REQUIRED` (место освобождается), журнал ушёл
  вперёд — `VOICE_REJECT_REASON_E2E_STALE` (место держится, блок — снова).
  Прежний вход одним кадром с блоком, где участник журнала — человек (его id),
  ядро принимает ещё один выпуск (Р369): такое подключение у человека в канале
  одно, новое выбивает прежнее.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.UpdateVoiceState",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :connection_id, 3, type: :fixed64, json_name: "connectionId"
  field :self_mute, 4, type: :bool, json_name: "selfMute"
  field :self_deaf, 5, type: :bool, json_name: "selfDeaf"
  field :self_video, 6, type: :bool, json_name: "selfVideo"
  field :self_stream, 7, type: :bool, json_name: "selfStream"
  field :watching, 8, repeated: true, type: :fixed64
  field :e2e_block, 9, type: :bytes, json_name: "e2eBlock"

  field :node_latencies, 10,
    repeated: true,
    type: Kitsulan.Gateway.V1.VoiceNodeLatency,
    json_name: "nodeLatencies"
end

defmodule Kitsulan.Gateway.V1.VoiceNodeLatency do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.VoiceNodeLatency",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :node_id, 1, type: :fixed64, json_name: "nodeId"
  field :rtt_ms, 2, type: :uint32, json_name: "rttMs"
end

defmodule Kitsulan.Gateway.V1.Hello do
  @moduledoc """
  --- Кадры сервера ---
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.Hello",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :min_protocol_version, 1, type: :uint32, json_name: "minProtocolVersion"
  field :max_protocol_version, 2, type: :uint32, json_name: "maxProtocolVersion"
  field :heartbeat_interval_ms, 3, type: :uint32, json_name: "heartbeatIntervalMs"
  field :instance, 4, type: Kitsulan.Common.V1.InstanceInfo
  field :server_time_ms, 5, type: :int64, json_name: "serverTimeMs"
end

defmodule Kitsulan.Gateway.V1.HeartbeatAck do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.HeartbeatAck",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Gateway.V1.VisitEvent do
  @moduledoc """
  Гильдия на момент снимка — в `GuildCreated` (вступил, создал): структура,
  без участников и присутствия (Р21). Участников клиент берёт
  `RequestMembers` или лентой участников для открытой гильдии.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.VisitEvent",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :kind, 0

  field :opened, 1, type: Kitsulan.Gateway.V1.GuildCreated, oneof: 0
  field :ended, 2, type: Kitsulan.Gateway.V1.GuildDeleted, oneof: 0

  field :message_created, 3,
    type: Kitsulan.Gateway.V1.MessageCreated,
    json_name: "messageCreated",
    oneof: 0

  field :message_updated, 4,
    type: Kitsulan.Gateway.V1.MessageUpdated,
    json_name: "messageUpdated",
    oneof: 0

  field :messages_deleted, 5,
    type: Kitsulan.Gateway.V1.MessagesDeleted,
    json_name: "messagesDeleted",
    oneof: 0
end

defmodule Kitsulan.Gateway.V1.GuildSnapshot do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildSnapshot",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
  field :channels, 2, repeated: true, type: Kitsulan.Guild.V1.Channel
  field :roles, 3, repeated: true, type: Kitsulan.Guild.V1.Role
  field :self_member, 4, type: Kitsulan.Guild.V1.Member, json_name: "selfMember"
  field :member_count, 5, type: :uint32, json_name: "memberCount"
  field :online_count, 6, type: :uint32, json_name: "onlineCount"

  field :channel_states, 7,
    repeated: true,
    type: Kitsulan.Message.V1.ChannelState,
    json_name: "channelStates"

  field :lobby_version, 8, type: :uint64, json_name: "lobbyVersion"
  field :lobby, 9, type: Kitsulan.Page.V1.Page

  field :voice_states, 10,
    repeated: true,
    type: Kitsulan.Gateway.V1.VoiceState,
    json_name: "voiceStates"

  field :emojis, 11, repeated: true, type: Kitsulan.Guild.V1.GuildEmoji
  field :stickers, 12, repeated: true, type: Kitsulan.Guild.V1.GuildSticker
  field :threads, 13, repeated: true, type: Kitsulan.Thread.V1.Thread
end

defmodule Kitsulan.Gateway.V1.Synced do
  @moduledoc """
  Ответ на `Sync`: разница по каждому потоку (Ш5.3б).

  Поток аккаунта (Р87) — строки с версией больше присланной (при 0 — все):
  настройки, уведомления, блокировки (снятые — с `blocked` = false), личные
  каналы. Списки сообществ и каналов — всегда целиком: чего в них нет, того у
  человека больше нет (вышел, удалили), — надгробий не нужно.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.Synced",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :session_id, 1, type: :bytes, json_name: "sessionId"
  field :user, 2, type: Kitsulan.Identity.V1.User
  field :account_version, 3, type: :uint64, json_name: "accountVersion"
  field :user_settings, 4, type: Kitsulan.Settings.V1.UserSettings, json_name: "userSettings"

  field :notification_settings, 5,
    repeated: true,
    type: Kitsulan.Settings.V1.NotificationSettings,
    json_name: "notificationSettings"

  field :blocks, 6, repeated: true, type: Kitsulan.Relationship.V1.Block

  field :direct_channels, 7,
    repeated: true,
    type: Kitsulan.Direct.V1.DirectChannel,
    json_name: "directChannels"

  field :guilds, 8, repeated: true, type: Kitsulan.Gateway.V1.GuildSync

  field :channel_states, 9,
    repeated: true,
    type: Kitsulan.Message.V1.ChannelState,
    json_name: "channelStates"

  field :read_states, 10,
    repeated: true,
    type: Kitsulan.Message.V1.ReadState,
    json_name: "readStates"

  field :users, 11, repeated: true, type: Kitsulan.Identity.V1.User
  field :instance_version, 12, type: :uint64, json_name: "instanceVersion"
  field :home, 13, type: Kitsulan.Page.V1.Page
  field :totp_enabled, 14, type: :bool, json_name: "totpEnabled"
  field :client_build, 15, type: :string, json_name: "clientBuild"

  field :profile_images, 16,
    type: Kitsulan.Identity.V1.ProfileImagesTicket,
    json_name: "profileImages"

  field :direct_calls, 17,
    repeated: true,
    type: Kitsulan.Gateway.V1.DirectCall,
    json_name: "directCalls"

  field :about, 18, type: Kitsulan.Identity.V1.ProfileAbout

  field :instance_health, 19,
    type: Kitsulan.Gateway.V1.InstanceHealth,
    json_name: "instanceHealth"

  field :passkeys, 20, repeated: true, type: Kitsulan.Identity.V1.Credential
  field :visit, 21, type: Kitsulan.Gateway.V1.GuildSnapshot
  field :pinned_direct_ids, 22, repeated: true, type: :fixed64, json_name: "pinnedDirectIds"
  field :friendships, 23, repeated: true, type: Kitsulan.Relationship.V1.Friendship

  field :user_notes, 24,
    repeated: true,
    type: Kitsulan.Gateway.V1.UserNote,
    json_name: "userNotes"

  field :passkey_mfa, 25, type: :bool, json_name: "passkeyMfa"

  field :direct_groups, 26,
    repeated: true,
    type: Kitsulan.Direct.V1.DirectGroup,
    json_name: "directGroups"
end

defmodule Kitsulan.Gateway.V1.GuildSync do
  @moduledoc """
  Сообщество в `Synced`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildSync",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :version, 2, type: :uint64
  field :structure, 3, type: Kitsulan.Gateway.V1.GuildStructure
  field :self_member, 4, type: Kitsulan.Guild.V1.Member, json_name: "selfMember"
  field :member_count, 5, type: :uint32, json_name: "memberCount"
  field :online_count, 6, type: :uint32, json_name: "onlineCount"
  field :lobby_version, 7, type: :uint64, json_name: "lobbyVersion"
  field :lobby, 8, type: Kitsulan.Page.V1.Page

  field :voice_states, 9,
    repeated: true,
    type: Kitsulan.Gateway.V1.VoiceState,
    json_name: "voiceStates"

  field :threads, 10, repeated: true, type: Kitsulan.Thread.V1.Thread
end

defmodule Kitsulan.Gateway.V1.GuildStructure do
  @moduledoc """
  Структура сообщества целиком (Р86): видимые человеку каналы.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildStructure",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
  field :channels, 2, repeated: true, type: Kitsulan.Guild.V1.Channel
  field :roles, 3, repeated: true, type: Kitsulan.Guild.V1.Role
  field :emojis, 4, repeated: true, type: Kitsulan.Guild.V1.GuildEmoji
  field :stickers, 5, repeated: true, type: Kitsulan.Guild.V1.GuildSticker
end

defmodule Kitsulan.Gateway.V1.Resumed do
  @moduledoc """
  Resume принят; дальше идут пропущенные долговечные события начиная с
  `last_seq + 1`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.Resumed",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Gateway.V1.InvalidSession do
  @moduledoc """
  Сессию продолжить нельзя.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.InvalidSession",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :resumable, 1, type: :bool
  field :identify_spread_ms, 2, type: :uint32, json_name: "identifySpreadMs"
end

defmodule Kitsulan.Gateway.V1.Reconnect do
  @moduledoc """
  Сервер просит переподключиться (перезапуск, перенос). Resume удастся, если
  сервер сохранил буфер сессии; иначе придёт `InvalidSession`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.Reconnect",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :delay_ms, 1, type: :uint32, json_name: "delayMs"
end

defmodule Kitsulan.Gateway.V1.RateLimited do
  @moduledoc """
  Клиент шлёт слишком часто. Перед закрытием `CLOSE_CODE_RATE_LIMITED`
  сервер всегда шлёт этот кадр.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.RateLimited",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :retry_after_ms, 1, type: :uint32, json_name: "retryAfterMs"
end

defmodule Kitsulan.Gateway.V1.Event do
  @moduledoc """
  Событие. Получают все сессии, которым оно видно по правам.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.Event",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :kind, 0

  field :guild_created, 1,
    type: Kitsulan.Gateway.V1.GuildCreated,
    json_name: "guildCreated",
    oneof: 0

  field :guild_updated, 2,
    type: Kitsulan.Gateway.V1.GuildUpdated,
    json_name: "guildUpdated",
    oneof: 0

  field :guild_deleted, 3,
    type: Kitsulan.Gateway.V1.GuildDeleted,
    json_name: "guildDeleted",
    oneof: 0

  field :channel_created, 4,
    type: Kitsulan.Gateway.V1.ChannelCreated,
    json_name: "channelCreated",
    oneof: 0

  field :channel_updated, 5,
    type: Kitsulan.Gateway.V1.ChannelUpdated,
    json_name: "channelUpdated",
    oneof: 0

  field :channel_deleted, 6,
    type: Kitsulan.Gateway.V1.ChannelDeleted,
    json_name: "channelDeleted",
    oneof: 0

  field :role_created, 7,
    type: Kitsulan.Gateway.V1.RoleCreated,
    json_name: "roleCreated",
    oneof: 0

  field :role_updated, 8,
    type: Kitsulan.Gateway.V1.RoleUpdated,
    json_name: "roleUpdated",
    oneof: 0

  field :role_deleted, 9,
    type: Kitsulan.Gateway.V1.RoleDeleted,
    json_name: "roleDeleted",
    oneof: 0

  field :member_added, 10,
    type: Kitsulan.Gateway.V1.MemberAdded,
    json_name: "memberAdded",
    oneof: 0

  field :member_updated, 11,
    type: Kitsulan.Gateway.V1.MemberUpdated,
    json_name: "memberUpdated",
    oneof: 0

  field :member_removed, 12,
    type: Kitsulan.Gateway.V1.MemberRemoved,
    json_name: "memberRemoved",
    oneof: 0

  field :message_created, 13,
    type: Kitsulan.Gateway.V1.MessageCreated,
    json_name: "messageCreated",
    oneof: 0

  field :message_updated, 14,
    type: Kitsulan.Gateway.V1.MessageUpdated,
    json_name: "messageUpdated",
    oneof: 0

  field :messages_deleted, 15,
    type: Kitsulan.Gateway.V1.MessagesDeleted,
    json_name: "messagesDeleted",
    oneof: 0

  field :read_state_updated, 16,
    type: Kitsulan.Gateway.V1.ReadStateUpdated,
    json_name: "readStateUpdated",
    oneof: 0

  field :user_updated, 17,
    type: Kitsulan.Gateway.V1.UserUpdated,
    json_name: "userUpdated",
    oneof: 0

  field :notification_settings_updated, 18,
    type: Kitsulan.Gateway.V1.NotificationSettingsUpdated,
    json_name: "notificationSettingsUpdated",
    oneof: 0

  field :direct_channel_created, 19,
    type: Kitsulan.Gateway.V1.DirectChannelCreated,
    json_name: "directChannelCreated",
    oneof: 0

  field :direct_channel_updated, 20,
    type: Kitsulan.Gateway.V1.DirectChannelUpdated,
    json_name: "directChannelUpdated",
    oneof: 0

  field :block_updated, 21,
    type: Kitsulan.Gateway.V1.BlockUpdated,
    json_name: "blockUpdated",
    oneof: 0

  field :members_chunk, 22,
    type: Kitsulan.Gateway.V1.MembersChunk,
    json_name: "membersChunk",
    oneof: 0

  field :presence_updated, 23,
    type: Kitsulan.Gateway.V1.PresenceUpdated,
    json_name: "presenceUpdated",
    oneof: 0

  field :typing_started, 24,
    type: Kitsulan.Gateway.V1.TypingStarted,
    json_name: "typingStarted",
    oneof: 0

  field :guild_counts_updated, 25,
    type: Kitsulan.Gateway.V1.GuildCountsUpdated,
    json_name: "guildCountsUpdated",
    oneof: 0

  field :user_settings_updated, 26,
    type: Kitsulan.Gateway.V1.UserSettingsUpdated,
    json_name: "userSettingsUpdated",
    oneof: 0

  field :reaction_updated, 27,
    type: Kitsulan.Gateway.V1.ReactionUpdated,
    json_name: "reactionUpdated",
    oneof: 0

  field :pin_updated, 28, type: Kitsulan.Gateway.V1.PinUpdated, json_name: "pinUpdated", oneof: 0

  field :member_list_update, 29,
    type: Kitsulan.Gateway.V1.MemberListUpdate,
    json_name: "memberListUpdate",
    oneof: 0

  field :stream_version, 30,
    type: Kitsulan.Gateway.V1.StreamVersion,
    json_name: "streamVersion",
    oneof: 0

  field :instance_home_updated, 31,
    type: Kitsulan.Gateway.V1.InstanceHomeUpdated,
    json_name: "instanceHomeUpdated",
    oneof: 0

  field :guild_lobby_updated, 32,
    type: Kitsulan.Gateway.V1.GuildLobbyUpdated,
    json_name: "guildLobbyUpdated",
    oneof: 0

  field :voice_state_updated, 33,
    type: Kitsulan.Gateway.V1.VoiceStateUpdated,
    json_name: "voiceStateUpdated",
    oneof: 0

  field :voice_server_updated, 34,
    type: Kitsulan.Gateway.V1.VoiceServerUpdated,
    json_name: "voiceServerUpdated",
    oneof: 0

  field :voice_rejected, 35,
    type: Kitsulan.Gateway.V1.VoiceRejected,
    json_name: "voiceRejected",
    oneof: 0

  field :account_security_updated, 36,
    type: Kitsulan.Gateway.V1.AccountSecurityUpdated,
    json_name: "accountSecurityUpdated",
    oneof: 0

  field :client_update, 37,
    type: Kitsulan.Gateway.V1.ClientUpdate,
    json_name: "clientUpdate",
    oneof: 0

  field :direct_call_updated, 38,
    type: Kitsulan.Gateway.V1.DirectCallUpdated,
    json_name: "directCallUpdated",
    oneof: 0

  field :direct_call_ended, 39,
    type: Kitsulan.Gateway.V1.DirectCallEnded,
    json_name: "directCallEnded",
    oneof: 0

  field :guild_emojis_updated, 40,
    type: Kitsulan.Gateway.V1.GuildEmojisUpdated,
    json_name: "guildEmojisUpdated",
    oneof: 0

  field :guild_stickers_updated, 41,
    type: Kitsulan.Gateway.V1.GuildStickersUpdated,
    json_name: "guildStickersUpdated",
    oneof: 0

  field :reactions_cleared, 42,
    type: Kitsulan.Gateway.V1.ReactionsCleared,
    json_name: "reactionsCleared",
    oneof: 0

  field :instance_health_updated, 43,
    type: Kitsulan.Gateway.V1.InstanceHealthUpdated,
    json_name: "instanceHealthUpdated",
    oneof: 0

  field :new_login, 44, type: Kitsulan.Gateway.V1.NewLogin, json_name: "newLogin", oneof: 0

  field :call_chain_updated, 45,
    type: Kitsulan.Gateway.V1.CallChainUpdated,
    json_name: "callChainUpdated",
    oneof: 0

  field :thread_created, 46,
    type: Kitsulan.Gateway.V1.ThreadCreated,
    json_name: "threadCreated",
    oneof: 0

  field :thread_updated, 47,
    type: Kitsulan.Gateway.V1.ThreadUpdated,
    json_name: "threadUpdated",
    oneof: 0

  field :thread_deleted, 48,
    type: Kitsulan.Gateway.V1.ThreadDeleted,
    json_name: "threadDeleted",
    oneof: 0

  field :thread_member_updated, 49,
    type: Kitsulan.Gateway.V1.ThreadMemberUpdated,
    json_name: "threadMemberUpdated",
    oneof: 0

  field :thread_members_updated, 50,
    type: Kitsulan.Gateway.V1.ThreadMembersUpdated,
    json_name: "threadMembersUpdated",
    oneof: 0

  field :thread_list_sync, 51,
    type: Kitsulan.Gateway.V1.ThreadListSync,
    json_name: "threadListSync",
    oneof: 0

  field :thread_member_list, 52,
    type: Kitsulan.Gateway.V1.ThreadMemberList,
    json_name: "threadMemberList",
    oneof: 0

  field :voice_connection_reserved, 53,
    type: Kitsulan.Gateway.V1.VoiceConnectionReserved,
    json_name: "voiceConnectionReserved",
    oneof: 0

  field :channel_heads, 54,
    type: Kitsulan.Gateway.V1.ChannelHeads,
    json_name: "channelHeads",
    oneof: 0

  field :visit_event, 55, type: Kitsulan.Gateway.V1.VisitEvent, json_name: "visitEvent", oneof: 0

  field :user_note_updated, 59,
    type: Kitsulan.Gateway.V1.UserNote,
    json_name: "userNoteUpdated",
    oneof: 0

  field :instance_badges_changed, 60,
    type: Kitsulan.Gateway.V1.InstanceBadgesChanged,
    json_name: "instanceBadgesChanged",
    oneof: 0

  field :entrance_sound_play, 61,
    type: Kitsulan.Gateway.V1.EntranceSoundPlay,
    json_name: "entranceSoundPlay",
    oneof: 0

  field :entrance_sounds_changed, 62,
    type: Kitsulan.Gateway.V1.EntranceSoundsChanged,
    json_name: "entranceSoundsChanged",
    oneof: 0

  field :saved_media_changed, 63,
    type: Kitsulan.Gateway.V1.SavedMediaChanged,
    json_name: "savedMediaChanged",
    oneof: 0

  field :connections_changed, 64,
    type: Kitsulan.Gateway.V1.ConnectionsChanged,
    json_name: "connectionsChanged",
    oneof: 0

  field :inbox_changed, 56,
    type: Kitsulan.Gateway.V1.InboxChanged,
    json_name: "inboxChanged",
    oneof: 0

  field :direct_channel_closed, 65,
    type: Kitsulan.Gateway.V1.DirectChannelClosed,
    json_name: "directChannelClosed",
    oneof: 0

  field :profile_invalidated, 66,
    type: Kitsulan.Gateway.V1.ProfileInvalidated,
    json_name: "profileInvalidated",
    oneof: 0

  field :direct_group_changed, 67,
    type: Kitsulan.Gateway.V1.DirectGroupChanged,
    json_name: "directGroupChanged",
    oneof: 0

  field :direct_pins_updated, 57,
    type: Kitsulan.Gateway.V1.DirectPinsUpdated,
    json_name: "directPinsUpdated",
    oneof: 0

  field :friendship_updated, 58,
    type: Kitsulan.Relationship.V1.Friendship,
    json_name: "friendshipUpdated",
    oneof: 0
end

defmodule Kitsulan.Gateway.V1.InstanceBadgesChanged do
  @moduledoc """
  Сброс кеша профилей без сведений о получателях и правилах.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.InstanceBadgesChanged",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Gateway.V1.ProfileInvalidated do
  @moduledoc """
  Перечитать открытый профиль. Ноль сбрасывает все карточки без раскрытия причины.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ProfileInvalidated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Gateway.V1.UserNote do
  @moduledoc """
  Только сессиям автора. Пустой текст означает удаление.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.UserNote",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :target_id, 1, type: :fixed64, json_name: "targetId"
  field :note, 2, type: :string
end

defmodule Kitsulan.Gateway.V1.DirectChannelClosed do
  @moduledoc """
  Только сессиям закрывшего диалог. История остаётся в канале.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.DirectChannelClosed",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Gateway.V1.DirectPinsUpdated do
  @moduledoc """
  Новый порядок личных чатов. Пустой список снимает все закрепления.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.DirectPinsUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_ids, 1, repeated: true, type: :fixed64, json_name: "channelIds"
end

defmodule Kitsulan.Gateway.V1.InboxChanged do
  @moduledoc """
  Только сессиям владельца. Текст сообщения запрашивается с проверкой прав.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.InboxChanged",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :bookmarks_changed, 1, type: :bool, json_name: "bookmarksChanged"
  field :dismissed_ids, 2, repeated: true, type: :fixed64, json_name: "dismissedIds"
end

defmodule Kitsulan.Gateway.V1.ChannelHeads do
  @moduledoc """
  Пассивный режим (`Focus`, Р367): каналы вне фокуса, где что-то изменилось с прошлого кадра, — их
  головы на момент отправки. Канал с загруженной историей клиент догоняет по `pts` (`GetChannelChanges`).
  Не чаще раза в 10 с; при смене фокуса и режима — сразу; без соединения — после `Resumed`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ChannelHeads",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :heads, 1, repeated: true, type: Kitsulan.Message.V1.ChannelState
end

defmodule Kitsulan.Gateway.V1.ThreadCreated do
  @moduledoc """
  Ветка появилась для получателя (Р360): создана, его в неё добавили или она
  вернулась из архива. Получают участники и подписанные на ветки сообщества
  сессии (`SubscribeThreads.active`), которым она видна.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ThreadCreated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread, 1, type: Kitsulan.Thread.V1.Thread
  field :state, 2, type: Kitsulan.Message.V1.ChannelState
  field :newly_created, 3, type: :bool, json_name: "newlyCreated"
end

defmodule Kitsulan.Gateway.V1.ThreadUpdated do
  @moduledoc """
  Ветка изменилась — тем же получателям.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ThreadUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread, 1, type: Kitsulan.Thread.V1.Thread
end

defmodule Kitsulan.Gateway.V1.ThreadDeleted do
  @moduledoc """
  Ветка удалена или больше не видна получателю.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ThreadDeleted",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :thread_id, 2, type: :fixed64, json_name: "threadId"
  field :parent_id, 3, type: :fixed64, json_name: "parentId"
end

defmodule Kitsulan.Gateway.V1.ThreadMemberUpdated do
  @moduledoc """
  Своё участие в ветке изменилось — только своим сессиям. Не задано
  `member.joined_at_ms` (0) — вышел или убрали.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ThreadMemberUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :member, 2, type: Kitsulan.Thread.V1.ThreadMember
end

defmodule Kitsulan.Gateway.V1.ThreadMembersUpdated do
  @moduledoc """
  Участники ветки изменились — добавленным, убранным, участникам и
  подписанным сессиям.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ThreadMembersUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :thread_id, 2, type: :fixed64, json_name: "threadId"
  field :member_count, 3, type: :uint32, json_name: "memberCount"
  field :added, 4, repeated: true, type: Kitsulan.Thread.V1.ThreadMemberEntry
  field :removed_user_ids, 5, repeated: true, type: :fixed64, json_name: "removedUserIds"
end

defmodule Kitsulan.Gateway.V1.ThreadListSync do
  @moduledoc """
  Активные ветки сообщества, видимые человеку, — ответ на
  `SubscribeThreads.active`, и после того как человек стал видеть новые каналы
  (`channel_ids` — какие: ветки остальных каналов у клиента верны).
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ThreadListSync",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :threads, 2, repeated: true, type: Kitsulan.Thread.V1.Thread
  field :states, 3, repeated: true, type: Kitsulan.Message.V1.ChannelState
  field :channel_ids, 4, repeated: true, type: :fixed64, json_name: "channelIds"
end

defmodule Kitsulan.Gateway.V1.ThreadMemberList do
  @moduledoc """
  Список участников ветки целиком (`SubscribeThreads.member_list_thread_ids`):
  после подписки и с каждым изменением.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ThreadMemberList",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :thread_id, 2, type: :fixed64, json_name: "threadId"
  field :members, 3, repeated: true, type: Kitsulan.Thread.V1.ThreadMemberEntry
end

defmodule Kitsulan.Gateway.V1.ClientUpdate do
  @moduledoc """
  На сервере новая сборка веб-клиента (Р279): её выложили — ядро заметило
  само, или администратор попросил обновиться (`kitsulan-admin
  clients-update`). Клиент с другой сборкой перезагружается: обычное —
  когда страница не на виду и человек не в голосе, срочное (`urgent`) —
  сразу, после короткого предупреждения. Пропущенное узнаётся из
  `Synced.client_build`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ClientUpdate",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :build, 1, type: :string
  field :urgent, 2, type: :bool
  field :force_reload, 3, type: :bool, json_name: "forceReload"
end

defmodule Kitsulan.Gateway.V1.InstanceHealth do
  @moduledoc """
  Есть ли беда на сервере (Р298) — по проверкам состояния ядра: часы, место на
  диске, бэкап, хранилище файлов. Подробности — в панели администратора (`/admin`). Только
  администратору инстанса: в `Synced` и событием, когда набор бед меняется.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.InstanceHealth",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :problems, 1, repeated: true, type: :string
end

defmodule Kitsulan.Gateway.V1.InstanceHealthUpdated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.InstanceHealthUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :health, 1, type: Kitsulan.Gateway.V1.InstanceHealth
end

defmodule Kitsulan.Gateway.V1.AccountSecurityUpdated do
  @moduledoc """
  Способы входа изменились — на этом или другом устройстве: включили или
  выключили код из приложения, его снял код сброса от администратора (Ш5.5а,
  П11), добавили, переименовали или удалили ключ (Ш5.5). Событие несёт всё
  целиком. Переподключившийся узнает то же из `Synced.totp_enabled` и
  `Synced.passkeys`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.AccountSecurityUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :totp_enabled, 1, type: :bool, json_name: "totpEnabled"
  field :passkeys, 2, repeated: true, type: Kitsulan.Identity.V1.Credential
  field :passkey_mfa, 3, type: :bool, json_name: "passkeyMfa"
end

defmodule Kitsulan.Gateway.V1.GuildLobbyUpdated do
  @moduledoc """
  Главная инстанса изменилась (Ш5.4а, Р112): страница целиком и её версия.
  Лобби сообщества изменили (Ш5.4в2, Р169) — всем участникам: лобби видят
  все (Р172).
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildLobbyUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :version, 2, type: :uint64
  field :page, 3, type: Kitsulan.Page.V1.Page
end

defmodule Kitsulan.Gateway.V1.InstanceHomeUpdated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.InstanceHomeUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :version, 1, type: :uint64
  field :page, 2, type: Kitsulan.Page.V1.Page
end

defmodule Kitsulan.Gateway.V1.GuildCreated do
  @moduledoc """
  Пользователь вступил в гильдию или она снова доступна.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildCreated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :snapshot, 1, type: Kitsulan.Gateway.V1.GuildSnapshot
end

defmodule Kitsulan.Gateway.V1.GuildUpdated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild, 1, type: Kitsulan.Guild.V1.Guild
end

defmodule Kitsulan.Gateway.V1.GuildDeleted do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildDeleted",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :unavailable, 2, type: :bool
end

defmodule Kitsulan.Gateway.V1.ChannelCreated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.ChannelCreated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Guild.V1.Channel
  field :state, 2, type: Kitsulan.Message.V1.ChannelState
end

defmodule Kitsulan.Gateway.V1.ChannelUpdated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.ChannelUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Guild.V1.Channel
end

defmodule Kitsulan.Gateway.V1.ChannelDeleted do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.ChannelDeleted",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Gateway.V1.RoleCreated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.RoleCreated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :role, 1, type: Kitsulan.Guild.V1.Role
end

defmodule Kitsulan.Gateway.V1.GuildEmojisUpdated do
  @moduledoc """
  Эмодзи сообщества изменились (Р292) — список целиком, как у Fluxer.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildEmojisUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :emojis, 2, repeated: true, type: Kitsulan.Guild.V1.GuildEmoji
end

defmodule Kitsulan.Gateway.V1.GuildStickersUpdated do
  @moduledoc """
  Стикеры сообщества изменились (Р292) — список целиком.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildStickersUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :stickers, 2, repeated: true, type: Kitsulan.Guild.V1.GuildSticker
end

defmodule Kitsulan.Gateway.V1.RoleUpdated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.RoleUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :role, 1, type: Kitsulan.Guild.V1.Role
end

defmodule Kitsulan.Gateway.V1.RoleDeleted do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.RoleDeleted",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :role_id, 2, type: :fixed64, json_name: "roleId"
end

defmodule Kitsulan.Gateway.V1.MemberAdded do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.MemberAdded",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :member, 1, type: Kitsulan.Guild.V1.Member
  field :user, 2, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Gateway.V1.MemberUpdated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.MemberUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :member, 1, type: Kitsulan.Guild.V1.Member
end

defmodule Kitsulan.Gateway.V1.MemberRemoved do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.MemberRemoved",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Gateway.V1.MessageCreated do
  @moduledoc """
  Изменения канала несут `pts`: `MessageCreated`, `MessageUpdated`,
  `MessagesDeleted`, `ReactionUpdated`, `ReactionsCleared`, `PinUpdated`.
  Клиент применяет событие, если `pts == свой + 1`; меньше или равно —
  уже применено; больше — пропуск: придержать события канала, догнать
  `GetChannelChanges`, применить придержанное.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.MessageCreated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message, 1, type: Kitsulan.Message.V1.Message
  field :pts, 2, type: :uint64
  field :users, 3, repeated: true, type: Kitsulan.Identity.V1.User
  field :members, 4, repeated: true, type: Kitsulan.Guild.V1.Member
end

defmodule Kitsulan.Gateway.V1.MessageUpdated do
  @moduledoc """
  Сообщение изменено: правка текста, появилось превью вложения и т. п.
  Клиент сливает его в уже существующий объект.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.MessageUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message, 1, type: Kitsulan.Message.V1.Message
  field :pts, 2, type: :uint64
  field :users, 3, repeated: true, type: Kitsulan.Identity.V1.User
  field :members, 4, repeated: true, type: Kitsulan.Guild.V1.Member
end

defmodule Kitsulan.Gateway.V1.MessagesDeleted do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.MessagesDeleted",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_ids, 3, repeated: true, type: :fixed64, json_name: "messageIds"
  field :pts, 4, type: :uint64
end

defmodule Kitsulan.Gateway.V1.ReactionUpdated do
  @moduledoc """
  Реакция поставлена или снята (Р75). Одно и то же событие всем, кто видит
  канал: «поставил ли сам» (`message.v1.Reaction.me`) клиент меняет, только
  если `user_id` — он сам. Сообщения нет в кеше — событие пропускается, а
  `pts` двигается: сводку принесёт история.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ReactionUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
  field :user_id, 4, type: :fixed64, json_name: "userId"
  field :emoji, 5, type: :string
  field :added, 6, type: :bool
  field :count, 7, type: :uint32
  field :pts, 8, type: :uint64
end

defmodule Kitsulan.Gateway.V1.ReactionsCleared do
  @moduledoc """
  Модератор снял все реакции сообщения или все одним эмодзи (Р294): сводка
  теряет этот эмодзи или пустеет целиком. Сообщения нет в кеше — событие
  пропускается, а `pts` двигается.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ReactionsCleared",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
  field :emoji, 4, type: :string
  field :pts, 5, type: :uint64
end

defmodule Kitsulan.Gateway.V1.PinUpdated do
  @moduledoc """
  Сообщение закреплено или откреплено (Р75): у сообщения в кеше меняется
  `pinned_at_ms`; открытый список закреплённых клиент правит сам или
  перечитывает `GetPinnedMessages`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.PinUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
  field :user_id, 4, type: :fixed64, json_name: "userId"
  field :pinned_at_ms, 5, type: :int64, json_name: "pinnedAtMs"
  field :pts, 6, type: :uint64
end

defmodule Kitsulan.Gateway.V1.ReadStateUpdated do
  @moduledoc """
  Прочитанное изменилось: на другом устройстве того же пользователя или
  пришло упоминание (растёт `mention_count`).
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.ReadStateUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :read_state, 1, type: Kitsulan.Message.V1.ReadState, json_name: "readState"
end

defmodule Kitsulan.Gateway.V1.UserUpdated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.UserUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user, 1, type: Kitsulan.Identity.V1.User
  field :about, 2, type: Kitsulan.Identity.V1.ProfileAbout
end

defmodule Kitsulan.Gateway.V1.NotificationSettingsUpdated do
  @moduledoc """
  Настройка уведомлений изменилась на другом устройстве.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.NotificationSettingsUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :settings, 1, type: Kitsulan.Settings.V1.NotificationSettings
end

defmodule Kitsulan.Gateway.V1.UserSettingsUpdated do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.UserSettingsUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :settings, 1, type: Kitsulan.Settings.V1.UserSettings
end

defmodule Kitsulan.Gateway.V1.DirectChannelCreated do
  @moduledoc """
  Личный канал появился: пользователь открыл его на другом устройстве или
  собеседник прислал первое сообщение (приходит раньше этого сообщения).
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.DirectChannelCreated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Direct.V1.DirectChannel
  field :state, 2, type: Kitsulan.Message.V1.ChannelState
  field :peer, 3, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Gateway.V1.DirectChannelUpdated do
  @moduledoc """
  Изменилось `can_send`: общих гильдий не осталось или появились снова,
  блокировка поставлена или снята.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.DirectChannelUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel, 1, type: Kitsulan.Direct.V1.DirectChannel
end

defmodule Kitsulan.Gateway.V1.BlockUpdated do
  @moduledoc """
  Блокировка изменилась на другом устройстве того же пользователя.
  Заблокированному это событие не приходит.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.BlockUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :blocked, 2, type: :bool
end

defmodule Kitsulan.Gateway.V1.MembersChunk do
  @moduledoc """
  Мимолётное: ответ на `RequestMembers` этого соединения. После разрыва
  клиент запрашивает снова.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.MembersChunk",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :members, 2, repeated: true, type: Kitsulan.Guild.V1.Member
  field :users, 3, repeated: true, type: Kitsulan.Identity.V1.User
  field :presences, 4, repeated: true, type: Kitsulan.Gateway.V1.Presence
  field :nonce, 5, type: :fixed64
  field :done, 6, type: :bool
end

defmodule Kitsulan.Gateway.V1.PresenceUpdated do
  @moduledoc """
  Мимолётное. Сессия получает его один раз на пользователя, сколько бы общих
  гильдий у них ни было. В гильдиях больше `presence_full_guild_limit` —
  только для тех, за кем следит `WatchPresence`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.PresenceUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :presence, 1, type: Kitsulan.Gateway.V1.Presence
end

defmodule Kitsulan.Gateway.V1.TypingStarted do
  @moduledoc """
  Мимолётное. Гаснет само через `ttl_ms` или раньше — с `MessageCreated`
  того же автора в том же канале.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.TypingStarted",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :user_id, 3, type: :fixed64, json_name: "userId"
  field :ttl_ms, 4, type: :uint32, json_name: "ttlMs"
end

defmodule Kitsulan.Gateway.V1.GuildCountsUpdated do
  @moduledoc """
  Мимолётное, не чаще раза в несколько секунд на гильдию.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.GuildCountsUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :member_count, 2, type: :uint32, json_name: "memberCount"
  field :online_count, 3, type: :uint32, json_name: "onlineCount"
end

defmodule Kitsulan.Gateway.V1.MemberListGroup do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.MemberListGroup",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :kind, 1, type: Kitsulan.Gateway.V1.MemberListGroupKind, enum: true
  field :role_id, 2, type: :fixed64, json_name: "roleId"
  field :count, 3, type: :uint32
end

defmodule Kitsulan.Gateway.V1.MemberListMember do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.MemberListMember",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :member, 1, type: Kitsulan.Guild.V1.Member
  field :user, 2, type: Kitsulan.Identity.V1.User
  field :status, 3, type: Kitsulan.Gateway.V1.PresenceStatus, enum: true
  field :mobile, 4, type: :bool
  field :custom_status, 5, type: Kitsulan.Settings.V1.CustomStatus, json_name: "customStatus"
end

defmodule Kitsulan.Gateway.V1.MemberListRow do
  @moduledoc """
  Строка списка: заголовок группы или участник под ним.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.MemberListRow",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :kind, 0

  field :group, 1, type: Kitsulan.Gateway.V1.MemberListGroup, oneof: 0
  field :member, 2, type: Kitsulan.Gateway.V1.MemberListMember, oneof: 0
end

defmodule Kitsulan.Gateway.V1.MemberListSync do
  @moduledoc """
  Строки одного диапазона целиком: клиент заменяет ими всё, что было в нём.
  Строк меньше диапазона — список короче.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.MemberListSync",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :range, 1, type: Kitsulan.Gateway.V1.RowRange
  field :rows, 2, repeated: true, type: Kitsulan.Gateway.V1.MemberListRow
end

defmodule Kitsulan.Gateway.V1.MemberListOp do
  @moduledoc """
  Изменение одной строки (Р372), как у Fluxer: `index` — номер строки во всём
  списке в тот момент, когда изменение применяется (изменения кадра — по
  порядку).
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.MemberListOp",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :op, 0

  field :index, 1, type: :uint32
  field :insert, 2, type: Kitsulan.Gateway.V1.MemberListRow, oneof: 0
  field :update, 3, type: Kitsulan.Gateway.V1.MemberListRow, oneof: 0
  field :delete, 4, type: :bool, oneof: 0
end

defmodule Kitsulan.Gateway.V1.MemberListUpdate do
  @moduledoc """
  Мимолётное. Список участников канала (Р76): участники, которым виден
  канал; каналы с одинаковой видимостью делят один список (`list_id`). Группы
  по порядку: поднятые роли по позиции (сверху — сильнее), «в сети», «не в
  сети»; пустые группы не приходят и строк не занимают; внутри группы — по
  имени (ник, отображаемое имя, имя пользователя) без учёта регистра. В
  гильдии больше 1000 участников (настройка инстанса) группы «не в сети» нет,
  а `member_count` считает и их.

  Первое событие после подписки — сразу, дальше — не чаще раза в 500 мс и
  только диапазоны, где что-то изменилось. В гильдиях больше
  `presence_full_guild_limit` статус в строках заменяет `PresenceUpdated`.

  Подписчику с `SubscribeMemberList.row_ops` (Р372) — окно версиями. Без
  `base` — окно целиком: строки всех `ranges` в `syncs`; так при подписке,
  смене канала, повторе той же подписки и после кадра, пропущенного без
  соединения. С `base` — изменения окна версии `base`: сначала `ops` по
  порядку, потом `syncs` — диапазоны, которых в окне не было; строки вне
  `ranges` клиент отбрасывает. Получилось не то, что обещают `groups` (или
  у клиента другая версия), — клиент повторяет подписку, и ядро присылает
  окно целиком.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.MemberListUpdate",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :list_id, 3, type: :fixed64, json_name: "listId"
  field :member_count, 4, type: :uint32, json_name: "memberCount"
  field :online_count, 5, type: :uint32, json_name: "onlineCount"
  field :groups, 6, repeated: true, type: Kitsulan.Gateway.V1.MemberListGroup
  field :syncs, 7, repeated: true, type: Kitsulan.Gateway.V1.MemberListSync
  field :version, 8, type: :uint32
  field :base, 9, proto3_optional: true, type: :uint32
  field :ops, 10, repeated: true, type: Kitsulan.Gateway.V1.MemberListOp
  field :ranges, 11, repeated: true, type: Kitsulan.Gateway.V1.RowRange
end

defmodule Kitsulan.Gateway.V1.VoiceState do
  @moduledoc """
  Голосовое состояние подключения (Ш7, Р258): в каком голосовом канале и с
  какими флагами. У человека их может быть несколько — по одному на
  подключение (Р369). Живёт в процессе сообщества или личного канала, без базы;
  после перезапуска ядра восстанавливается из LiveKit.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.VoiceState",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :user_id, 3, type: :fixed64, json_name: "userId"
  field :connection_id, 4, type: :fixed64, json_name: "connectionId"
  field :mute, 5, type: :bool
  field :deaf, 6, type: :bool
  field :self_mute, 7, type: :bool, json_name: "selfMute"
  field :self_deaf, 8, type: :bool, json_name: "selfDeaf"
  field :self_video, 9, type: :bool, json_name: "selfVideo"
  field :self_stream, 10, type: :bool, json_name: "selfStream"
  field :suppress, 11, type: :bool
  field :user, 12, type: Kitsulan.Identity.V1.User
  field :member, 13, type: Kitsulan.Guild.V1.Member
  field :watching, 14, repeated: true, type: :fixed64
  field :stage_id, 15, proto3_optional: true, type: :fixed64, json_name: "stageId"
  field :stage_topic, 16, type: :string, json_name: "stageTopic"
  field :request_to_speak_ms, 17, type: :int64, json_name: "requestToSpeakMs"
end

defmodule Kitsulan.Gateway.V1.VoiceStateUpdated do
  @moduledoc """
  Мимолётное: голосовое состояние изменилось — вошёл (после подтверждения
  LiveKit), вышел, перенесли, поменял флаги. Всем, кто видит канал; своё —
  и самому человеку на всех его сессиях. Вход в другой канал — одно событие с
  новым каналом.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.VoiceStateUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :state, 1, type: Kitsulan.Gateway.V1.VoiceState
end

defmodule Kitsulan.Gateway.V1.VoiceServerUpdated do
  @moduledoc """
  Мимолётное, только сессии, приславшей `UpdateVoiceState`: куда и с чем
  подключиться к LiveKit. Приходит и при переносе модератором — с новым
  каналом, и при переезде звонка на другой узел (Р341: прежний узел упал или
  удалён) — с тем же каналом и новым `endpoint`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.VoiceServerUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :connection_id, 3, type: :fixed64, json_name: "connectionId"
  field :token, 4, type: :string
  field :endpoint, 5, type: :string
  field :e2ee, 6, type: :bool
end

defmodule Kitsulan.Gateway.V1.VoiceRejected do
  @moduledoc """
  Мимолётное, только сессии, приславшей `UpdateVoiceState`: войти нельзя.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.VoiceRejected",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :reason, 3, type: Kitsulan.Gateway.V1.VoiceRejectReason, enum: true
end

defmodule Kitsulan.Gateway.V1.VoiceConnectionReserved do
  @moduledoc """
  Мимолётное, только сессии, приславшей `UpdateVoiceState`: вход в
  зашифрованный звонок (Р369) — ядро держит место за подключением 30 с и ждёт
  тот же кадр с этим `connection_id` и блоком журнала, где id участника — этот
  номер.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.VoiceConnectionReserved",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :connection_id, 3, type: :fixed64, json_name: "connectionId"
end

defmodule Kitsulan.Gateway.V1.CallChainUpdated do
  @moduledoc """
  Мимолётное: журнал зашифрованного звонка изменился (Ш7д, Р324–Р327) — сессиям
  людей, чьи подключения в этом канале (и ждущие подтверждения LiveKit).

  Журнал — по образцу групповых звонков Telegram (`tde2e`): блоки с составом
  участников и общим ключом, зашифрованным для каждого, и рассылки сверки эмодзи
  (обязательство, затем раскрытие). Ядро только проверяет и упорядочивает их и
  ключа не знает. Журнал живёт в памяти, пока идёт звонок (Р326): после
  перезапуска ядра он начинается заново — нулевым блоком первого вошедшего.

  Пропуск видно по номерам: следующий блок — высоты `height` + число блоков,
  следующая рассылка — номер `broadcast_offset` + их число; пропущенное — из
  `voice.v1.GetCallChain`.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.CallChainUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :blocks, 3, repeated: true, type: :bytes
  field :height, 4, type: :int64
  field :broadcasts, 5, repeated: true, type: :bytes
  field :broadcast_offset, 6, type: :int64, json_name: "broadcastOffset"
  field :departed, 7, repeated: true, type: :fixed64
end

defmodule Kitsulan.Gateway.V1.DirectCall do
  @moduledoc """
  Звонок в личном канале (Р283): идёт, пока кто-то в голосе канала или
  кому-то звонят. Вызов (`direct.v1.RingDirectCall`) звенит собеседнику на
  всех его устройствах 30 секунд или пока он не войдёт, не откажется
  (`StopDirectCallRinging`) или звонящий не отменит вызов. Звонок кончается,
  когда из голоса ушёл последний и никому не звонят.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.DirectCall",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :ringing, 3, repeated: true, type: :fixed64

  field :voice_states, 4,
    repeated: true,
    type: Kitsulan.Gateway.V1.VoiceState,
    json_name: "voiceStates"

  field :voice_node, 5, type: :fixed64, json_name: "voiceNode"
end

defmodule Kitsulan.Gateway.V1.DirectCallUpdated do
  @moduledoc """
  Мимолётное: звонок начался или изменился. Обоим участникам канала, если
  канал им виден; вызов делает канал видимым собеседнику.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.DirectCallUpdated",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :call, 1, type: Kitsulan.Gateway.V1.DirectCall
end

defmodule Kitsulan.Gateway.V1.DirectCallEnded do
  @moduledoc """
  Мимолётное: звонок кончился.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.DirectCallEnded",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Gateway.V1.StreamVersion do
  @moduledoc """
  Поток дошёл до версии (Ш5.3б): приходит следом за событиями изменения
  потока. Клиент сдвигает свою версию, применив их; пропуск номера
  аккаунта значит, что изменение ещё в пути (версии идут подряд, Р87).
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.StreamVersion",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :kind, 1, type: Kitsulan.Gateway.V1.StreamKind, enum: true
  field :id, 2, type: :fixed64
  field :version, 3, type: :uint64
end

defmodule Kitsulan.Gateway.V1.Mutation do
  @moduledoc """
  Изменение от клиента (Ш5.3г, Р89, Р104): запрос существующей команды в
  конверте с id. Мутации одного соединения выполняются по порядку; ответ —
  `MutationResult`. Повтор (после обрыва) с тем же клиентом и id отвечает
  сохранённым, не выполняясь снова. Правила команды — те же, что у её вызова
  по HTTP.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.Mutation",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :kind, 0

  field :client_id, 1, type: :fixed64, json_name: "clientId"
  field :mutation_id, 2, type: :fixed64, json_name: "mutationId"
  field :issued_at_ms, 3, type: :int64, json_name: "issuedAtMs"
  field :actor_id, 4, type: :fixed64, json_name: "actorId"
  field :signature, 5, type: :bytes

  field :send_message, 10,
    type: Kitsulan.Message.V1.SendMessageRequest,
    json_name: "sendMessage",
    oneof: 0

  field :edit_message, 11,
    type: Kitsulan.Message.V1.EditMessageRequest,
    json_name: "editMessage",
    oneof: 0

  field :delete_messages, 12,
    type: Kitsulan.Message.V1.DeleteMessagesRequest,
    json_name: "deleteMessages",
    oneof: 0

  field :add_reaction, 13,
    type: Kitsulan.Message.V1.AddReactionRequest,
    json_name: "addReaction",
    oneof: 0

  field :remove_reaction, 14,
    type: Kitsulan.Message.V1.RemoveReactionRequest,
    json_name: "removeReaction",
    oneof: 0

  field :pin_message, 15,
    type: Kitsulan.Message.V1.PinMessageRequest,
    json_name: "pinMessage",
    oneof: 0

  field :unpin_message, 16,
    type: Kitsulan.Message.V1.UnpinMessageRequest,
    json_name: "unpinMessage",
    oneof: 0

  field :ack_read, 17, type: Kitsulan.Message.V1.AckReadRequest, json_name: "ackRead", oneof: 0

  field :set_user_settings, 18,
    type: Kitsulan.Settings.V1.SetUserSettingsRequest,
    json_name: "setUserSettings",
    oneof: 0

  field :set_notification_settings, 19,
    type: Kitsulan.Settings.V1.SetNotificationSettingsRequest,
    json_name: "setNotificationSettings",
    oneof: 0

  field :set_blocked, 20,
    type: Kitsulan.Relationship.V1.SetBlockedRequest,
    json_name: "setBlocked",
    oneof: 0

  field :ack_home, 21, type: Kitsulan.Home.V1.AckHomeRequest, json_name: "ackHome", oneof: 0

  field :suppress_embeds, 22,
    type: Kitsulan.Message.V1.SuppressEmbedsRequest,
    json_name: "suppressEmbeds",
    oneof: 0

  field :pin_attachment_to_node, 23,
    type: Kitsulan.Message.V1.PinAttachmentToNodeRequest,
    json_name: "pinAttachmentToNode",
    oneof: 0

  field :edit_attachment, 24,
    type: Kitsulan.Message.V1.EditAttachmentRequest,
    json_name: "editAttachment",
    oneof: 0

  field :clear_reactions, 25,
    type: Kitsulan.Message.V1.ClearReactionsRequest,
    json_name: "clearReactions",
    oneof: 0

  field :delete_attachment, 26,
    type: Kitsulan.Message.V1.DeleteAttachmentRequest,
    json_name: "deleteAttachment",
    oneof: 0
end

defmodule Kitsulan.Gateway.V1.MutationResult do
  @moduledoc """
  Ответ на `Mutation`. Мимолётный (`seq` 0): не дошёл — клиент повторит
  мутацию, и повтор ответит сохранённым.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.MutationResult",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :mutation_id, 1, type: :fixed64, json_name: "mutationId"
  field :response, 2, type: :bytes
  field :error, 3, type: Kitsulan.Common.V1.Error
  field :details, 4, repeated: true, type: Kitsulan.Gateway.V1.ErrorDetail
end

defmodule Kitsulan.Gateway.V1.ErrorDetail do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.ErrorDetail",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :type, 1, type: :string
  field :value, 2, type: :bytes
end

defmodule Kitsulan.Gateway.V1.NewLogin do
  @moduledoc """
  Новое устройство вошло в учётную запись (Р317): любым способом — паролем
  (после кода из приложения, если он включён), ключом, кодом восстановления или
  с подтверждением с другого устройства; создание учётной записи — не вход.
  Все сессии человека, кроме самой новой и подтвердившей, показывают, кто и
  откуда вошёл: если это был не он — устройство можно отозвать. Мимолётное:
  пропустившему — список устройств.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.NewLogin",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :device_id, 1, type: :fixed64, json_name: "deviceId"
  field :device_name, 2, type: :string, json_name: "deviceName"
  field :client, 3, type: Kitsulan.Common.V1.ClientInfo
  field :remote_ip, 4, type: :string, json_name: "remoteIp"
  field :approved_by_device_id, 5, type: :fixed64, json_name: "approvedByDeviceId"
end

defmodule Kitsulan.Gateway.V1.EntranceSoundPlay do
  @moduledoc """
  Одноразовое событие участникам комнаты, без повтора при Resume.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.EntranceSoundPlay",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :user_id, 1, type: :fixed64, json_name: "userId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :guild_id, 3, type: :fixed64, json_name: "guildId"
  field :sound_id, 4, type: :fixed64, json_name: "soundId"
  field :hash, 5, type: :string
  field :duration_ms, 6, type: :uint32, json_name: "durationMs"
  field :ticket, 7, type: :string
end

defmodule Kitsulan.Gateway.V1.EntranceSoundsChanged do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.EntranceSoundsChanged",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Gateway.V1.SavedMediaChanged do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.SavedMediaChanged",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Gateway.V1.ConnectionsChanged do
  use Protobuf,
    full_name: "kitsulan.gateway.v1.ConnectionsChanged",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :connections, 1, repeated: true, type: Kitsulan.Identity.V1.ProfileConnection
end

defmodule Kitsulan.Gateway.V1.DirectGroupChanged do
  @moduledoc """
  Без group, если участие завершено.
  """

  use Protobuf,
    full_name: "kitsulan.gateway.v1.DirectGroupChanged",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :group, 2, type: Kitsulan.Direct.V1.DirectGroup
end
