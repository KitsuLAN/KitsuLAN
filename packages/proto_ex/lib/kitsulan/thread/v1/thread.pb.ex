defmodule Kitsulan.Thread.V1.ThreadKind do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.thread.v1.ThreadKind",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :THREAD_KIND_UNSPECIFIED, 0
  field :THREAD_KIND_PUBLIC, 1
  field :THREAD_KIND_PRIVATE, 2
  field :THREAD_KIND_ANNOUNCEMENT, 3
end

defmodule Kitsulan.Thread.V1.ThreadNotify do
  @moduledoc """
  Как ветка уведомляет участника; не задано — как его канал.
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.thread.v1.ThreadNotify",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :THREAD_NOTIFY_UNSPECIFIED, 0
  field :THREAD_NOTIFY_ALL, 1
  field :THREAD_NOTIFY_MENTIONS, 2
  field :THREAD_NOTIFY_NONE, 3
end

defmodule Kitsulan.Thread.V1.ArchivedScope do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.thread.v1.ArchivedScope",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ARCHIVED_SCOPE_UNSPECIFIED, 0
  field :ARCHIVED_SCOPE_PUBLIC, 1
  field :ARCHIVED_SCOPE_PRIVATE, 2
  field :ARCHIVED_SCOPE_JOINED_PRIVATE, 3
end

defmodule Kitsulan.Thread.V1.ThreadSearchSort do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.thread.v1.ThreadSearchSort",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :THREAD_SEARCH_SORT_UNSPECIFIED, 0
  field :THREAD_SEARCH_SORT_LAST_MESSAGE_TIME, 1
  field :THREAD_SEARCH_SORT_CREATION_TIME, 2
end

defmodule Kitsulan.Thread.V1.Thread do
  use Protobuf,
    full_name: "kitsulan.thread.v1.Thread",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :parent_id, 3, type: :fixed64, json_name: "parentId"
  field :kind, 4, type: Kitsulan.Thread.V1.ThreadKind, enum: true
  field :owner_id, 5, type: :fixed64, json_name: "ownerId"
  field :name, 6, type: :string
  field :archived, 7, type: :bool
  field :locked, 8, type: :bool
  field :invitable, 9, type: :bool
  field :auto_archive_minutes, 10, type: :uint32, json_name: "autoArchiveMinutes"
  field :archived_at_ms, 11, type: :int64, json_name: "archivedAtMs"
  field :created_at_ms, 12, type: :int64, json_name: "createdAtMs"
  field :slowmode_ms, 13, type: :uint32, json_name: "slowmodeMs"
  field :message_count, 14, type: :uint32, json_name: "messageCount"
  field :total_message_sent, 15, type: :uint32, json_name: "totalMessageSent"
  field :member_count, 16, type: :uint32, json_name: "memberCount"
  field :from_message, 17, type: :bool, json_name: "fromMessage"
  field :last_message_id, 18, type: :fixed64, json_name: "lastMessageId"
  field :self_member, 19, type: Kitsulan.Thread.V1.ThreadMember, json_name: "selfMember"
  field :applied_tags, 20, repeated: true, type: :fixed64, json_name: "appliedTags"
  field :pinned, 21, type: :bool
end

defmodule Kitsulan.Thread.V1.ThreadMember do
  use Protobuf,
    full_name: "kitsulan.thread.v1.ThreadMember",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
  field :joined_at_ms, 3, type: :int64, json_name: "joinedAtMs"
  field :interacted, 4, type: :bool
  field :notify, 5, type: Kitsulan.Thread.V1.ThreadNotify, enum: true
  field :muted, 6, type: :bool
  field :muted_until_ms, 7, type: :int64, json_name: "mutedUntilMs"
end

defmodule Kitsulan.Thread.V1.CreateThreadRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.CreateThreadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :name, 3, type: :string
  field :kind, 4, type: Kitsulan.Thread.V1.ThreadKind, enum: true
  field :auto_archive_minutes, 5, type: :uint32, json_name: "autoArchiveMinutes"
  field :slowmode_ms, 6, proto3_optional: true, type: :uint32, json_name: "slowmodeMs"
  field :invitable, 7, proto3_optional: true, type: :bool
end

defmodule Kitsulan.Thread.V1.CreateThreadResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.CreateThreadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread, 1, type: Kitsulan.Thread.V1.Thread
end

defmodule Kitsulan.Thread.V1.GetThreadRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.GetThreadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
end

defmodule Kitsulan.Thread.V1.GetThreadResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.GetThreadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread, 1, type: Kitsulan.Thread.V1.Thread
end

defmodule Kitsulan.Thread.V1.JoinThreadRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.JoinThreadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
end

defmodule Kitsulan.Thread.V1.JoinThreadResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.JoinThreadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Thread.V1.LeaveThreadRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.LeaveThreadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
end

defmodule Kitsulan.Thread.V1.LeaveThreadResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.LeaveThreadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Thread.V1.AddThreadMemberRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.AddThreadMemberRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Thread.V1.AddThreadMemberResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.AddThreadMemberResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Thread.V1.RemoveThreadMemberRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.RemoveThreadMemberRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
  field :user_id, 2, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Thread.V1.RemoveThreadMemberResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.RemoveThreadMemberResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Thread.V1.PostTags do
  @moduledoc """
  Незаданное поле не меняется.
  """

  use Protobuf,
    full_name: "kitsulan.thread.v1.PostTags",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :ids, 1, repeated: true, type: :fixed64
end

defmodule Kitsulan.Thread.V1.UpdateThreadRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.UpdateThreadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
  field :name, 2, proto3_optional: true, type: :string
  field :archived, 3, proto3_optional: true, type: :bool
  field :locked, 4, proto3_optional: true, type: :bool

  field :auto_archive_minutes, 5,
    proto3_optional: true,
    type: :uint32,
    json_name: "autoArchiveMinutes"

  field :slowmode_ms, 6, proto3_optional: true, type: :uint32, json_name: "slowmodeMs"
  field :invitable, 7, proto3_optional: true, type: :bool
  field :applied_tags, 8, type: Kitsulan.Thread.V1.PostTags, json_name: "appliedTags"
  field :pinned, 9, proto3_optional: true, type: :bool
end

defmodule Kitsulan.Thread.V1.UpdateThreadResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.UpdateThreadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread, 1, type: Kitsulan.Thread.V1.Thread
end

defmodule Kitsulan.Thread.V1.DeleteThreadRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.DeleteThreadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
end

defmodule Kitsulan.Thread.V1.DeleteThreadResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.DeleteThreadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Thread.V1.ListArchivedThreadsRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.ListArchivedThreadsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :scope, 2, type: Kitsulan.Thread.V1.ArchivedScope, enum: true
  field :before_ms, 3, type: :int64, json_name: "beforeMs"
  field :before_thread_id, 4, type: :fixed64, json_name: "beforeThreadId"
  field :limit, 5, type: :uint32
end

defmodule Kitsulan.Thread.V1.ListArchivedThreadsResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.ListArchivedThreadsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :threads, 1, repeated: true, type: Kitsulan.Thread.V1.Thread
  field :has_more, 2, type: :bool, json_name: "hasMore"
end

defmodule Kitsulan.Thread.V1.UpdateThreadMemberSettingsRequest do
  @moduledoc """
  Незаданное поле не меняется.
  """

  use Protobuf,
    full_name: "kitsulan.thread.v1.UpdateThreadMemberSettingsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
  field :notify, 2, proto3_optional: true, type: Kitsulan.Thread.V1.ThreadNotify, enum: true
  field :muted, 3, proto3_optional: true, type: :bool
  field :muted_until_ms, 4, proto3_optional: true, type: :int64, json_name: "mutedUntilMs"
end

defmodule Kitsulan.Thread.V1.UpdateThreadMemberSettingsResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.UpdateThreadMemberSettingsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :member, 1, type: Kitsulan.Thread.V1.ThreadMember
end

defmodule Kitsulan.Thread.V1.GetForumUnreadsRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.GetForumUnreadsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :threads, 2, repeated: true, type: Kitsulan.Thread.V1.ForumCursor
end

defmodule Kitsulan.Thread.V1.ForumCursor do
  use Protobuf,
    full_name: "kitsulan.thread.v1.ForumCursor",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
  field :ack_message_id, 2, type: :fixed64, json_name: "ackMessageId"
end

defmodule Kitsulan.Thread.V1.GetForumUnreadsResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.GetForumUnreadsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :threads, 1, repeated: true, type: Kitsulan.Thread.V1.ForumUnread
end

defmodule Kitsulan.Thread.V1.ForumUnread do
  use Protobuf,
    full_name: "kitsulan.thread.v1.ForumUnread",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
  field :count, 2, type: :uint32
end

defmodule Kitsulan.Thread.V1.SearchThreadsRequest do
  use Protobuf,
    full_name: "kitsulan.thread.v1.SearchThreadsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :name, 2, type: :string
  field :archived, 3, proto3_optional: true, type: :bool
  field :limit, 4, type: :uint32
  field :offset, 5, type: :uint32
  field :tags, 6, repeated: true, type: :fixed64
  field :match_all, 7, type: :bool, json_name: "matchAll"
  field :sort, 8, type: Kitsulan.Thread.V1.ThreadSearchSort, enum: true
end

defmodule Kitsulan.Thread.V1.SearchThreadsResponse do
  use Protobuf,
    full_name: "kitsulan.thread.v1.SearchThreadsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :threads, 1, repeated: true, type: Kitsulan.Thread.V1.Thread
  field :has_more, 2, type: :bool, json_name: "hasMore"
  field :total, 3, type: :uint32
end

defmodule Kitsulan.Thread.V1.ThreadMemberEntry do
  @moduledoc """
  Участник ветки с его участием в сообществе и карточкой — для списков
  участников ветки (`gateway.v1.ThreadMembersUpdated`, `gateway.v1.ThreadMemberList`).
  """

  use Protobuf,
    full_name: "kitsulan.thread.v1.ThreadMemberEntry",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_member, 1, type: Kitsulan.Thread.V1.ThreadMember, json_name: "threadMember"
  field :member, 2, type: Kitsulan.Guild.V1.Member
  field :user, 3, type: Kitsulan.Identity.V1.User
end
