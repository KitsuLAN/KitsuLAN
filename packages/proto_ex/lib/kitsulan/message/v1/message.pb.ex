defmodule Kitsulan.Message.V1.EmbedKind do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.message.v1.EmbedKind",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :EMBED_KIND_UNSPECIFIED, 0
  field :EMBED_KIND_LINK, 1
  field :EMBED_KIND_ARTICLE, 2
  field :EMBED_KIND_IMAGE, 3
end

defmodule Kitsulan.Message.V1.MessageKind do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.message.v1.MessageKind",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :MESSAGE_KIND_UNSPECIFIED, 0
  field :MESSAGE_KIND_CALL, 1
  field :MESSAGE_KIND_RELEASE, 2
  field :MESSAGE_KIND_CHANNEL_FOLLOW, 3
  field :MESSAGE_KIND_THREAD_CREATED, 4
  field :MESSAGE_KIND_THREAD_MEMBER_ADDED, 5
  field :MESSAGE_KIND_THREAD_MEMBER_REMOVED, 6
  field :MESSAGE_KIND_THREAD_RENAMED, 7
  field :MESSAGE_KIND_MEMBER_JOINED, 8
end

defmodule Kitsulan.Message.V1.SearchScope do
  @moduledoc """
  Где искать (Р309).
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.message.v1.SearchScope",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :SEARCH_SCOPE_UNSPECIFIED, 0
  field :SEARCH_SCOPE_GUILD, 1
  field :SEARCH_SCOPE_DIRECT, 2
  field :SEARCH_SCOPE_GUILDS, 3
  field :SEARCH_SCOPE_ALL, 4
end

defmodule Kitsulan.Message.V1.SearchHas do
  @moduledoc """
  Что есть в сообщении (`has:`).
  """

  use Protobuf,
    enum: true,
    full_name: "kitsulan.message.v1.SearchHas",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :SEARCH_HAS_UNSPECIFIED, 0
  field :SEARCH_HAS_FILE, 1
  field :SEARCH_HAS_IMAGE, 2
  field :SEARCH_HAS_VIDEO, 3
  field :SEARCH_HAS_SOUND, 4
  field :SEARCH_HAS_STICKER, 5
  field :SEARCH_HAS_EMBED, 6
  field :SEARCH_HAS_LINK, 7
end

defmodule Kitsulan.Message.V1.SearchSort do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.message.v1.SearchSort",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :SEARCH_SORT_UNSPECIFIED, 0
  field :SEARCH_SORT_RELEVANCE, 1
end

defmodule Kitsulan.Message.V1.SearchAuthorType do
  use Protobuf,
    enum: true,
    full_name: "kitsulan.message.v1.SearchAuthorType",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :SEARCH_AUTHOR_TYPE_UNSPECIFIED, 0
  field :SEARCH_AUTHOR_TYPE_USER, 1
  field :SEARCH_AUTHOR_TYPE_BOT, 2
  field :SEARCH_AUTHOR_TYPE_WEBHOOK, 3
end

defmodule Kitsulan.Message.V1.Attachment do
  @moduledoc """
  Вложение — блоб в Kitsunebi (docs/contracts/kitsunebi_passport.md).
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.Attachment",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blake3, 1, type: :bytes
  field :size_bytes, 2, type: :uint64, json_name: "sizeBytes"
  field :file_name, 3, type: :string, json_name: "fileName"
  field :mime_type, 4, type: :string, json_name: "mimeType"
  field :width, 5, type: :uint32
  field :height, 6, type: :uint32
  field :thumbnail_blake3, 7, type: :bytes, json_name: "thumbnailBlake3"
  field :thumbhash, 8, type: :bytes
  field :spoiler, 9, type: :bool
  field :description, 10, type: :string
  field :node_until_ms, 11, type: :int64, json_name: "nodeUntilMs"
  field :pinned_to_node, 12, type: :bool, json_name: "pinnedToNode"
  field :sensitive, 13, type: :bool
  field :media_check, 14, type: :string, json_name: "mediaCheck"
end

defmodule Kitsulan.Message.V1.Embed do
  @moduledoc """
  Превью ссылки (Ш6в): карточку собрал Kitsunebi по OpenGraph, Twitter-карточкам
  и `<title>`. Плееров и встроенных страниц нет (Р225).
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.Embed",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :kind, 1, type: Kitsulan.Message.V1.EmbedKind, enum: true
  field :url, 2, type: :string
  field :title, 3, type: :string
  field :description, 4, type: :string
  field :site_name, 5, type: :string, json_name: "siteName"
  field :color, 6, proto3_optional: true, type: :fixed32
  field :image, 7, type: Kitsulan.Message.V1.Attachment
  field :rich, 8, type: :bool
  field :fields, 9, repeated: true, type: Kitsulan.Message.V1.EmbedField
  field :author_name, 10, type: :string, json_name: "authorName"
  field :author_url, 11, type: :string, json_name: "authorUrl"
  field :footer_text, 12, type: :string, json_name: "footerText"
  field :timestamp, 13, type: :string
  field :thumbnail, 14, type: Kitsulan.Message.V1.Attachment
  field :author_icon, 15, type: Kitsulan.Message.V1.Attachment, json_name: "authorIcon"
  field :footer_icon, 16, type: Kitsulan.Message.V1.Attachment, json_name: "footerIcon"
end

defmodule Kitsulan.Message.V1.EmbedField do
  use Protobuf,
    full_name: "kitsulan.message.v1.EmbedField",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :name, 1, type: :string
  field :value, 2, type: :string
  field :inline, 3, type: :bool
end

defmodule Kitsulan.Message.V1.ReplyPreview do
  @moduledoc """
  Краткий вид сообщения, на которое ответили.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ReplyPreview",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message_id, 1, type: :fixed64, json_name: "messageId"
  field :author_id, 2, type: :fixed64, json_name: "authorId"
  field :content_preview, 3, type: :string, json_name: "contentPreview"
  field :has_attachments, 4, type: :bool, json_name: "hasAttachments"
  field :deleted, 5, type: :bool
end

defmodule Kitsulan.Message.V1.Message do
  use Protobuf,
    full_name: "kitsulan.message.v1.Message",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message_id, 1, type: :fixed64, json_name: "messageId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :channel_id, 3, type: :fixed64, json_name: "channelId"
  field :author_id, 4, type: :fixed64, json_name: "authorId"
  field :content, 5, type: :string
  field :edited_at_ms, 6, type: :int64, json_name: "editedAtMs"
  field :attachments, 7, repeated: true, type: Kitsulan.Message.V1.Attachment
  field :reply_to, 8, type: Kitsulan.Message.V1.ReplyPreview, json_name: "replyTo"
  field :mention_user_ids, 9, repeated: true, type: :fixed64, json_name: "mentionUserIds"
  field :mention_role_ids, 10, repeated: true, type: :fixed64, json_name: "mentionRoleIds"
  field :mention_everyone, 11, type: :bool, json_name: "mentionEveryone"
  field :nonce, 12, type: :fixed64
  field :reactions, 13, repeated: true, type: Kitsulan.Message.V1.Reaction
  field :pinned_at_ms, 14, type: :int64, json_name: "pinnedAtMs"
  field :embeds, 15, repeated: true, type: Kitsulan.Message.V1.Embed
  field :embeds_suppressed, 16, type: :bool, json_name: "embedsSuppressed"
  field :kind, 17, type: Kitsulan.Message.V1.MessageKind, enum: true
  field :call, 18, type: Kitsulan.Message.V1.CallInfo
  field :stickers, 19, repeated: true, type: Kitsulan.Message.V1.MessageSticker
  field :release, 20, type: Kitsulan.Message.V1.ReleaseInfo
  field :forward, 21, type: Kitsulan.Message.V1.ForwardedMessage
  field :torrents, 22, repeated: true, type: Kitsulan.Message.V1.TrackedTorrent
  field :published, 23, type: :bool
  field :crosspost, 24, type: Kitsulan.Message.V1.CrosspostInfo
  field :follow, 25, type: Kitsulan.Message.V1.ChannelFollowInfo
  field :thread, 26, type: Kitsulan.Thread.V1.Thread
  field :thread_notice, 27, type: Kitsulan.Message.V1.ThreadNotice, json_name: "threadNotice"
  field :thread_roles_capped, 28, type: :bool, json_name: "threadRolesCapped"
  field :webhook_id, 29, type: :fixed64, json_name: "webhookId"
  field :webhook_name, 30, type: :string, json_name: "webhookName"
  field :visit_inserted_at_ms, 31, type: :int64, json_name: "visitInsertedAtMs"
  field :notification_nsfw, 32, type: :bool, json_name: "notificationNsfw"
end

defmodule Kitsulan.Message.V1.ThreadNotice do
  @moduledoc """
  Что случилось с веткой (Р360): создана — в канале ветки, участник добавлен
  или убран и новое имя — в самой ветке.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ThreadNotice",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread_id, 1, type: :fixed64, json_name: "threadId"
  field :name, 2, type: :string
  field :user_id, 3, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Message.V1.TrackedTorrent do
  @moduledoc """
  Чужой торрент сообщения (Р357): `.torrent`-вложение или magnet-ссылка текста.
  Узел Kitsunebi только сводит людей в его рое — байтов раздачи не хранит и не
  раздаёт. Приватные торренты (BEP 27) не берутся: они ходят только через свой
  трекер.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.TrackedTorrent",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :info_hash, 1, type: :bytes, json_name: "infoHash"
  field :info_hash_v2, 2, type: :bytes, json_name: "infoHashV2"
  field :name, 3, type: :string
  field :size, 4, type: :uint64
  field :file_count, 5, type: :uint32, json_name: "fileCount"
  field :attachment_index, 6, proto3_optional: true, type: :uint32, json_name: "attachmentIndex"
end

defmodule Kitsulan.Message.V1.ForwardedMessage do
  @moduledoc """
  Пересланное сообщение (Р351) — снимок на момент пересылки: правка и удаление
  исходного его не меняют. Упоминания в снимке никого не уведомляют. Файлы и
  картинки превью снимка — копии в неймспейсе канала пересылки: их открывает
  билет этого канала (`GetAttachmentTicket`).
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ForwardedMessage",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
  field :created_at_ms, 4, type: :int64, json_name: "createdAtMs"
  field :edited_at_ms, 5, type: :int64, json_name: "editedAtMs"
  field :content, 6, type: :string
  field :mention_user_ids, 7, repeated: true, type: :fixed64, json_name: "mentionUserIds"
  field :mention_role_ids, 8, repeated: true, type: :fixed64, json_name: "mentionRoleIds"
  field :attachments, 9, repeated: true, type: Kitsulan.Message.V1.Attachment
  field :embeds, 10, repeated: true, type: Kitsulan.Message.V1.Embed
  field :stickers, 11, repeated: true, type: Kitsulan.Message.V1.MessageSticker
end

defmodule Kitsulan.Message.V1.ReleaseInfo do
  @moduledoc """
  Версия релиза в канале «Релизы» (Р307, `release.v1`): что опубликовало это
  сообщение. Список файлов с путями — в манифесте: его и файлы узел отдаёт без
  входа (`{files_url}/v1/public/{blake3}`).
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ReleaseInfo",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :name, 1, type: :string
  field :version, 2, type: :string
  field :notes, 3, type: :string
  field :seq, 4, type: :uint64
  field :manifest, 5, type: :bytes
  field :file_count, 6, type: :uint32, json_name: "fileCount"
  field :size_bytes, 7, type: :uint64, json_name: "sizeBytes"
  field :namespace, 8, type: :string
  field :superseded, 9, type: :bool
  field :withdrawn, 10, type: :bool
end

defmodule Kitsulan.Message.V1.MessageSticker do
  @moduledoc """
  Стикер в сообщении (Р292).
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.MessageSticker",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :sticker_id, 1, type: :fixed64, json_name: "stickerId"
  field :name, 2, type: :string
  field :animated, 3, type: :bool
end

defmodule Kitsulan.Message.V1.CrosspostInfo do
  @moduledoc """
  Копия публикации новостного канала в канале-подписчике (Р359). Автора у
  копии нет (`author_id` 0) — её показывают от «сообщество #канал» со значком
  сообщества. Упоминания копии никого не зовут. Правка исходного, убранный
  из него файл и его удаление доходят до копии: у удалённого — текст
  «[Исходное сообщение удалено]» (его рисует клиент), без файлов и превью.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.CrosspostInfo",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :follow_id, 1, type: :fixed64, json_name: "followId"
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :channel_id, 3, type: :fixed64, json_name: "channelId"
  field :message_id, 4, type: :fixed64, json_name: "messageId"
  field :guild_name, 5, type: :string, json_name: "guildName"
  field :channel_name, 6, type: :string, json_name: "channelName"
  field :guild_icon_blake3, 7, type: :bytes, json_name: "guildIconBlake3"
  field :source_deleted, 8, type: :bool, json_name: "sourceDeleted"
end

defmodule Kitsulan.Message.V1.ChannelFollowInfo do
  @moduledoc """
  На что подписан канал (`MESSAGE_KIND_CHANNEL_FOLLOW`, Р359).
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ChannelFollowInfo",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :guild_name, 3, type: :string, json_name: "guildName"
  field :channel_name, 4, type: :string, json_name: "channelName"
end

defmodule Kitsulan.Message.V1.CallInfo do
  use Protobuf,
    full_name: "kitsulan.message.v1.CallInfo",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :participant_ids, 1, repeated: true, type: :fixed64, json_name: "participantIds"
  field :ended_at_ms, 2, type: :int64, json_name: "endedAtMs"
end

defmodule Kitsulan.Message.V1.Reaction do
  @moduledoc """
  Реакции сообщения одним эмодзи.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.Reaction",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :emoji, 1, type: :string
  field :count, 2, type: :uint32
  field :me, 3, type: :bool
end

defmodule Kitsulan.Message.V1.ChannelState do
  @moduledoc """
  Состояние потока сообщений канала. Метаданные канала — `guild.v1.Channel`,
  а это меняется с каждым сообщением и потому живёт отдельно.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ChannelState",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :pts, 3, type: :uint64
  field :last_message_id, 4, type: :fixed64, json_name: "lastMessageId"
end

defmodule Kitsulan.Message.V1.ReadState do
  @moduledoc """
  Прочитанное в канале.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ReadState",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :last_read_message_id, 3, type: :fixed64, json_name: "lastReadMessageId"
  field :unread_count, 4, type: :uint32, json_name: "unreadCount"
  field :mention_count, 5, type: :uint32, json_name: "mentionCount"
end

defmodule Kitsulan.Message.V1.AttachmentRef do
  @moduledoc """
  Вложение в запросе: блоб уже загружен в Kitsunebi по паспорту.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.AttachmentRef",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blake3, 1, type: :bytes
  field :file_name, 2, type: :string, json_name: "fileName"
  field :spoiler, 3, type: :bool
  field :description, 4, type: :string
  field :sensitive, 5, type: :bool
end

defmodule Kitsulan.Message.V1.ChannelChange do
  @moduledoc """
  Одно изменение канала при догонке.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ChannelChange",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :kind, 0

  field :pts, 1, type: :uint64
  field :upserted, 2, type: Kitsulan.Message.V1.Message, oneof: 0
  field :deleted, 3, type: Kitsulan.Message.V1.DeletedMessages, oneof: 0
end

defmodule Kitsulan.Message.V1.DeletedMessages do
  use Protobuf,
    full_name: "kitsulan.message.v1.DeletedMessages",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message_ids, 1, repeated: true, type: :fixed64, json_name: "messageIds"
end

defmodule Kitsulan.Message.V1.ChannelChanges do
  @moduledoc """
  Изменения канала после `since_pts` по порядку.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ChannelChanges",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :changes, 1, repeated: true, type: Kitsulan.Message.V1.ChannelChange
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
  field :members, 3, repeated: true, type: Kitsulan.Guild.V1.Member
  field :pts, 4, type: :uint64
  field :has_more, 5, type: :bool, json_name: "hasMore"
end

defmodule Kitsulan.Message.V1.ChannelTooLong do
  @moduledoc """
  Изменений слишком много или сервер их уже не хранит: клиент выбрасывает
  кеш канала целиком и начинает с присланных последних сообщений.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ChannelTooLong",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :messages, 1, repeated: true, type: Kitsulan.Message.V1.Message
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
  field :members, 3, repeated: true, type: Kitsulan.Guild.V1.Member
  field :pts, 4, type: :uint64
end

defmodule Kitsulan.Message.V1.PublishMessageRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.PublishMessageRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
end

defmodule Kitsulan.Message.V1.PublishMessageResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.PublishMessageResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
  field :message, 2, type: Kitsulan.Message.V1.Message
end

defmodule Kitsulan.Message.V1.CreateForumPostRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.CreateForumPostRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :name, 2, type: :string
  field :content, 3, type: :string
  field :attachments, 4, repeated: true, type: Kitsulan.Message.V1.AttachmentRef
  field :sticker_ids, 5, repeated: true, type: :fixed64, json_name: "stickerIds"
  field :applied_tags, 6, repeated: true, type: :fixed64, json_name: "appliedTags"
  field :auto_archive_minutes, 7, type: :uint32, json_name: "autoArchiveMinutes"
  field :nonce, 8, type: :fixed64
end

defmodule Kitsulan.Message.V1.CreateForumPostResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.CreateForumPostResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :thread, 1, type: Kitsulan.Thread.V1.Thread
  field :message, 2, type: Kitsulan.Message.V1.Message
  field :pts, 3, type: :uint64
end

defmodule Kitsulan.Message.V1.SendMessageRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.SendMessageRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :content, 3, type: :string
  field :nonce, 4, type: :fixed64
  field :reply_to_id, 5, type: :fixed64, json_name: "replyToId"
  field :attachments, 6, repeated: true, type: Kitsulan.Message.V1.AttachmentRef
  field :sticker_ids, 7, repeated: true, type: :fixed64, json_name: "stickerIds"
  field :forward, 8, type: Kitsulan.Message.V1.ForwardRef
  field :saved_media_id, 9, type: :fixed64, json_name: "savedMediaId"
  field :mention_reply_author, 10, type: :bool, json_name: "mentionReplyAuthor"
  field :notification_nsfw, 11, type: :bool, json_name: "notificationNsfw"
end

defmodule Kitsulan.Message.V1.ForwardRef do
  @moduledoc """
  Что переслать (Р351). Исходное — обычное сообщение или пересылка (звонок и
  версию релиза — нет, INVALID_ARGUMENT) в канале, который человек читает
  (`view_channel` и `read_history`). В канале пересылки — `send_messages`, с
  файлами — и `attach_files`; из канала 18+ — только в канал 18+
  (PERMISSION_DENIED). Файлы снимка ядро копирует в неймспейс канала
  пересылки; копию большого файла узел уже отпустил — FAILED_PRECONDITION
  `ERROR_REASON_NODE_COPY_GONE`.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.ForwardRef",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :attachment_indices, 3, repeated: true, type: :uint32, json_name: "attachmentIndices"
  field :embed_urls, 4, repeated: true, type: :string, json_name: "embedUrls"
end

defmodule Kitsulan.Message.V1.SendMessageResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.SendMessageResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message, 1, type: Kitsulan.Message.V1.Message
  field :pts, 2, type: :uint64
end

defmodule Kitsulan.Message.V1.EditMessageRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.EditMessageRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
  field :content, 4, type: :string
  field :issued_at_ms, 5, type: :int64, json_name: "issuedAtMs"
end

defmodule Kitsulan.Message.V1.EditMessageResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.EditMessageResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message, 1, type: Kitsulan.Message.V1.Message
  field :pts, 2, type: :uint64
  field :applied, 3, type: :bool
end

defmodule Kitsulan.Message.V1.DeleteMessagesRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.DeleteMessagesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_ids, 3, repeated: true, type: :fixed64, json_name: "messageIds"
end

defmodule Kitsulan.Message.V1.DeleteMessagesResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.DeleteMessagesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
end

defmodule Kitsulan.Message.V1.DeleteMyMessagesRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.DeleteMyMessagesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :scope, 0

  field :channel_id, 1, type: :fixed64, json_name: "channelId", oneof: 0
  field :guild_id, 2, type: :fixed64, json_name: "guildId", oneof: 0
  field :filter, 3, type: Kitsulan.Message.V1.MyMessagesFilter, oneof: 0
end

defmodule Kitsulan.Message.V1.MyMessagesFilter do
  use Protobuf,
    full_name: "kitsulan.message.v1.MyMessagesFilter",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :former_guilds_only, 1, type: :bool, json_name: "formerGuildsOnly"
  field :include_dms, 2, type: :bool, json_name: "includeDms"
  field :include_guilds, 3, type: :bool, json_name: "includeGuilds"
  field :include_only, 4, type: :bool, json_name: "includeOnly"
  field :guild_ids, 5, repeated: true, type: :fixed64, json_name: "guildIds"
  field :start_ms, 6, proto3_optional: true, type: :int64, json_name: "startMs"
  field :end_ms, 7, proto3_optional: true, type: :int64, json_name: "endMs"
end

defmodule Kitsulan.Message.V1.DeleteMyMessagesResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.DeleteMyMessagesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Message.V1.ClearChannelMessagesRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.ClearChannelMessagesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :range, 0

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :latest, 2, type: :uint32, oneof: 0
  field :all, 3, type: :bool, oneof: 0
  field :include_pinned, 4, type: :bool, json_name: "includePinned"
  field :before_id, 5, type: :fixed64, json_name: "beforeId"
end

defmodule Kitsulan.Message.V1.ClearChannelMessagesResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.ClearChannelMessagesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :deleted_count, 1, type: :uint32, json_name: "deletedCount"
  field :next_before_id, 2, type: :fixed64, json_name: "nextBeforeId"
end

defmodule Kitsulan.Message.V1.GetHistoryRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetHistoryRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :anchor, 0

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :before_id, 3, type: :fixed64, json_name: "beforeId", oneof: 0
  field :after_id, 4, type: :fixed64, json_name: "afterId", oneof: 0
  field :around_id, 5, type: :fixed64, json_name: "aroundId", oneof: 0
  field :limit, 6, type: :uint32
  field :visiting, 7, type: :bool
  field :include_read_cursor, 8, type: :bool, json_name: "includeReadCursor"
end

defmodule Kitsulan.Message.V1.GetHistoryResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetHistoryResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :messages, 1, repeated: true, type: Kitsulan.Message.V1.Message
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
  field :members, 3, repeated: true, type: Kitsulan.Guild.V1.Member
  field :has_older, 4, type: :bool, json_name: "hasOlder"
  field :has_newer, 5, type: :bool, json_name: "hasNewer"
  field :state, 6, type: Kitsulan.Message.V1.ChannelState
  field :thread_starter, 7, type: Kitsulan.Message.V1.Message, json_name: "threadStarter"
  field :last_read_message_id, 8, type: :fixed64, json_name: "lastReadMessageId"
end

defmodule Kitsulan.Message.V1.GetHistoriesRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetHistoriesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :requests, 1, repeated: true, type: Kitsulan.Message.V1.GetHistoryRequest
end

defmodule Kitsulan.Message.V1.GetHistoriesResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetHistoriesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channels, 1, repeated: true, type: Kitsulan.Message.V1.ChannelHistory
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
  field :members, 3, repeated: true, type: Kitsulan.Guild.V1.Member
end

defmodule Kitsulan.Message.V1.ChannelHistory do
  use Protobuf,
    full_name: "kitsulan.message.v1.ChannelHistory",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :result, 0

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :page, 2, type: Kitsulan.Message.V1.HistoryPage, oneof: 0
  field :error, 3, type: Kitsulan.Common.V1.Error, oneof: 0
end

defmodule Kitsulan.Message.V1.HistoryPage do
  @moduledoc """
  Окно истории канала — `GetHistoryResponse` без людей.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.HistoryPage",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :messages, 1, repeated: true, type: Kitsulan.Message.V1.Message
  field :has_older, 2, type: :bool, json_name: "hasOlder"
  field :has_newer, 3, type: :bool, json_name: "hasNewer"
  field :state, 4, type: Kitsulan.Message.V1.ChannelState
end

defmodule Kitsulan.Message.V1.GetChannelChangesRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetChannelChangesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :since_pts, 3, type: :uint64, json_name: "sincePts"
  field :limit, 4, type: :uint32
  field :max_lag, 5, type: :uint32, json_name: "maxLag"
end

defmodule Kitsulan.Message.V1.GetChannelChangesResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetChannelChangesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :result, 0

  field :changes, 1, type: Kitsulan.Message.V1.ChannelChanges, oneof: 0
  field :too_long, 2, type: Kitsulan.Message.V1.ChannelTooLong, json_name: "tooLong", oneof: 0
end

defmodule Kitsulan.Message.V1.AckReadRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.AckReadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
end

defmodule Kitsulan.Message.V1.AckReadResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.AckReadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :read_state, 1, type: Kitsulan.Message.V1.ReadState, json_name: "readState"
end

defmodule Kitsulan.Message.V1.MessageRevision do
  @moduledoc """
  Версия сообщения до правки.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.MessageRevision",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :content, 1, type: :string
  field :created_at_ms, 2, type: :int64, json_name: "createdAtMs"
end

defmodule Kitsulan.Message.V1.GetMessageRevisionsRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetMessageRevisionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
end

defmodule Kitsulan.Message.V1.GetMessageRevisionsResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetMessageRevisionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :revisions, 1, repeated: true, type: Kitsulan.Message.V1.MessageRevision
end

defmodule Kitsulan.Message.V1.AddReactionRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.AddReactionRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
  field :emoji, 4, type: :string
end

defmodule Kitsulan.Message.V1.AddReactionResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.AddReactionResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
end

defmodule Kitsulan.Message.V1.RemoveReactionRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.RemoveReactionRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
  field :emoji, 4, type: :string
  field :user_id, 5, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Message.V1.RemoveReactionResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.RemoveReactionResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
end

defmodule Kitsulan.Message.V1.GetReactionUsersRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetReactionUsersRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :emoji, 3, type: :string
  field :after_user_id, 4, type: :fixed64, json_name: "afterUserId"
  field :limit, 5, type: :uint32
end

defmodule Kitsulan.Message.V1.GetReactionUsersResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetReactionUsersResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :users, 1, repeated: true, type: Kitsulan.Identity.V1.User
  field :has_more, 2, type: :bool, json_name: "hasMore"
end

defmodule Kitsulan.Message.V1.ClearReactionsRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.ClearReactionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :emoji, 3, type: :string
end

defmodule Kitsulan.Message.V1.ClearReactionsResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.ClearReactionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
end

defmodule Kitsulan.Message.V1.PinMessageRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.PinMessageRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
end

defmodule Kitsulan.Message.V1.PinMessageResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.PinMessageResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
end

defmodule Kitsulan.Message.V1.UnpinMessageRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.UnpinMessageRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :message_id, 3, type: :fixed64, json_name: "messageId"
end

defmodule Kitsulan.Message.V1.UnpinMessageResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.UnpinMessageResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
end

defmodule Kitsulan.Message.V1.GetBookmarkIdsRequest do
  @moduledoc """
  Для меню сообщения без загрузки истории и билетов всех вложений.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.GetBookmarkIdsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Message.V1.GetBookmarkIdsResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetBookmarkIdsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message_ids, 1, repeated: true, type: :fixed64, json_name: "messageIds"
end

defmodule Kitsulan.Message.V1.GetBookmarksRequest do
  @moduledoc """
  Личные списки, по убыванию id сообщения. before_id — исключающая граница.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.GetBookmarksRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :before_id, 1, type: :fixed64, json_name: "beforeId"
  field :limit, 2, type: :uint32
end

defmodule Kitsulan.Message.V1.InboxEntry do
  use Protobuf,
    full_name: "kitsulan.message.v1.InboxEntry",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :message, 3, type: Kitsulan.Message.V1.Message
  field :members, 4, repeated: true, type: Kitsulan.Guild.V1.Member
end

defmodule Kitsulan.Message.V1.GetBookmarksResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetBookmarksResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :entries, 1, repeated: true, type: Kitsulan.Message.V1.InboxEntry
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Message.V1.SetBookmarkRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.SetBookmarkRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message_id, 1, type: :fixed64, json_name: "messageId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :saved, 3, type: :bool
end

defmodule Kitsulan.Message.V1.SetBookmarkResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.SetBookmarkResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Message.V1.GetRecentMentionsRequest do
  @moduledoc """
  Доставленные за семь дней. guild_id = 0 — все сообщества.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.GetRecentMentionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :before_id, 1, type: :fixed64, json_name: "beforeId"
  field :limit, 2, type: :uint32
  field :guild_id, 3, type: :fixed64, json_name: "guildId"
  field :exclude_everyone, 4, type: :bool, json_name: "excludeEveryone"
  field :exclude_roles, 5, type: :bool, json_name: "excludeRoles"
end

defmodule Kitsulan.Message.V1.GetRecentMentionsResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetRecentMentionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :entries, 1, repeated: true, type: Kitsulan.Message.V1.InboxEntry
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
end

defmodule Kitsulan.Message.V1.DismissMentionsRequest do
  @moduledoc """
  Убирает из личного списка, отметка прочтения канала меняется отдельно.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.DismissMentionsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :message_ids, 1, repeated: true, type: :fixed64, json_name: "messageIds"
end

defmodule Kitsulan.Message.V1.DismissMentionsResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.DismissMentionsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Message.V1.GetPinnedMessagesRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetPinnedMessagesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 2, type: :fixed64, json_name: "channelId"
end

defmodule Kitsulan.Message.V1.GetPinnedMessagesResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetPinnedMessagesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :messages, 1, repeated: true, type: Kitsulan.Message.V1.Message
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
  field :members, 3, repeated: true, type: Kitsulan.Guild.V1.Member
  field :state, 4, type: Kitsulan.Message.V1.ChannelState
end

defmodule Kitsulan.Message.V1.RequestAttachmentUploadRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.RequestAttachmentUploadRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :size_bytes, 2, type: :uint64, json_name: "sizeBytes"
end

defmodule Kitsulan.Message.V1.RequestAttachmentUploadResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.RequestAttachmentUploadResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :upload_url, 1, type: :string, json_name: "uploadUrl"
  field :passport, 2, type: :string
  field :max_bytes, 3, type: :uint64, json_name: "maxBytes"
  field :expires_at_ms, 4, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Message.V1.GetAttachmentTicketRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetAttachmentTicketRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :blake3, 2, type: :bytes
  field :message_id, 3, type: :fixed64, json_name: "messageId"
end

defmodule Kitsulan.Message.V1.ListSwarmPassesRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.ListSwarmPassesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :after_resource, 3, type: :string, json_name: "afterResource"
end

defmodule Kitsulan.Message.V1.ListSwarmPassesResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.ListSwarmPassesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :passes, 1, repeated: true, type: Kitsulan.Message.V1.SwarmPass
  field :next_resource, 2, type: :string, json_name: "nextResource"
end

defmodule Kitsulan.Message.V1.SwarmPass do
  use Protobuf,
    full_name: "kitsulan.message.v1.SwarmPass",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :resource, 1, type: :string
  field :web_blocked, 2, type: :bool, json_name: "webBlocked"
  field :pending, 3, type: :bool
  field :expires_at_ms, 4, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Message.V1.RevokeSwarmPassRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.RevokeSwarmPassRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :resource, 3, type: :string
end

defmodule Kitsulan.Message.V1.RevokeSwarmPassResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.RevokeSwarmPassResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pending, 1, type: :bool
end

defmodule Kitsulan.Message.V1.RevokeSwarmPassesRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.RevokeSwarmPassesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :guild_id, 1, type: :fixed64, json_name: "guildId"
  field :channel_id, 2, type: :fixed64, json_name: "channelId"
  field :user_id, 3, type: :fixed64, json_name: "userId"
end

defmodule Kitsulan.Message.V1.RevokeSwarmPassesResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.RevokeSwarmPassesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pending, 1, type: :bool
end

defmodule Kitsulan.Message.V1.GetAttachmentSwarmPassRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetAttachmentSwarmPassRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :blake3, 2, type: :bytes
  field :swarm, 3, type: :bytes
  field :download_only, 4, type: :bool, json_name: "downloadOnly"
end

defmodule Kitsulan.Message.V1.GetAttachmentSwarmPassResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetAttachmentSwarmPassResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blob_url, 1, type: :string, json_name: "blobUrl"
  field :passport, 2, type: :string
  field :expires_at_ms, 3, type: :int64, json_name: "expiresAtMs"
  field :announce_url, 4, type: :string, json_name: "announceUrl"
end

defmodule Kitsulan.Message.V1.SuppressEmbedsRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.SuppressEmbedsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :suppressed, 3, type: :bool
end

defmodule Kitsulan.Message.V1.SuppressEmbedsResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.SuppressEmbedsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
  field :message, 2, type: Kitsulan.Message.V1.Message
end

defmodule Kitsulan.Message.V1.EditAttachmentRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.EditAttachmentRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :index, 3, type: :uint32
  field :blake3, 4, type: :bytes
  field :spoiler, 5, proto3_optional: true, type: :bool
  field :description, 6, proto3_optional: true, type: :string
end

defmodule Kitsulan.Message.V1.EditAttachmentResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.EditAttachmentResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
  field :message, 2, type: Kitsulan.Message.V1.Message
end

defmodule Kitsulan.Message.V1.DeleteAttachmentRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.DeleteAttachmentRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :index, 3, type: :uint32
  field :blake3, 4, type: :bytes
end

defmodule Kitsulan.Message.V1.DeleteAttachmentResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.DeleteAttachmentResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
  field :message, 2, type: Kitsulan.Message.V1.Message
  field :deleted, 3, type: :bool
end

defmodule Kitsulan.Message.V1.PinAttachmentToNodeRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.PinAttachmentToNodeRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :blake3, 3, type: :bytes
  field :pinned, 4, type: :bool
end

defmodule Kitsulan.Message.V1.PinAttachmentToNodeResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.PinAttachmentToNodeResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :pts, 1, type: :uint64
  field :message, 2, type: Kitsulan.Message.V1.Message
end

defmodule Kitsulan.Message.V1.GetAttachmentTicketResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.GetAttachmentTicketResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :blob_url, 1, type: :string, json_name: "blobUrl"
  field :passport, 2, type: :string
  field :expires_at_ms, 3, type: :int64, json_name: "expiresAtMs"
end

defmodule Kitsulan.Message.V1.SearchMessagesRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.SearchMessagesRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :scope, 1, type: Kitsulan.Message.V1.SearchScope, enum: true
  field :guild_id, 2, type: :fixed64, json_name: "guildId"
  field :channel_ids, 3, repeated: true, type: :fixed64, json_name: "channelIds"
  field :exclude_channel_ids, 4, repeated: true, type: :fixed64, json_name: "excludeChannelIds"
  field :text, 5, type: :string
  field :phrases, 6, repeated: true, type: :string
  field :author_ids, 7, repeated: true, type: :fixed64, json_name: "authorIds"
  field :exclude_author_ids, 8, repeated: true, type: :fixed64, json_name: "excludeAuthorIds"
  field :mention_user_ids, 9, repeated: true, type: :fixed64, json_name: "mentionUserIds"

  field :exclude_mention_user_ids, 10,
    repeated: true,
    type: :fixed64,
    json_name: "excludeMentionUserIds"

  field :mention_everyone, 11, type: :bool, json_name: "mentionEveryone"
  field :pinned, 12, proto3_optional: true, type: :bool
  field :has, 13, repeated: true, type: Kitsulan.Message.V1.SearchHas, enum: true

  field :exclude_has, 14,
    repeated: true,
    type: Kitsulan.Message.V1.SearchHas,
    json_name: "excludeHas",
    enum: true

  field :link_hosts, 15, repeated: true, type: :string, json_name: "linkHosts"
  field :exclude_link_hosts, 16, repeated: true, type: :string, json_name: "excludeLinkHosts"
  field :filenames, 17, repeated: true, type: :string
  field :exclude_filenames, 18, repeated: true, type: :string, json_name: "excludeFilenames"
  field :extensions, 19, repeated: true, type: :string
  field :exclude_extensions, 20, repeated: true, type: :string, json_name: "excludeExtensions"
  field :min_id, 21, type: :fixed64, json_name: "minId"
  field :max_id, 22, type: :fixed64, json_name: "maxId"
  field :sort, 23, type: Kitsulan.Message.V1.SearchSort, enum: true
  field :ascending, 24, type: :bool
  field :include_nsfw, 25, type: :bool, json_name: "includeNsfw"
  field :page, 26, type: :uint32
  field :limit, 27, type: :uint32

  field :embed_kinds, 28,
    repeated: true,
    type: Kitsulan.Message.V1.EmbedKind,
    json_name: "embedKinds",
    enum: true

  field :exclude_embed_kinds, 29,
    repeated: true,
    type: Kitsulan.Message.V1.EmbedKind,
    json_name: "excludeEmbedKinds",
    enum: true

  field :embed_sites, 30, repeated: true, type: :string, json_name: "embedSites"
  field :exclude_embed_sites, 31, repeated: true, type: :string, json_name: "excludeEmbedSites"

  field :author_types, 32,
    repeated: true,
    type: Kitsulan.Message.V1.SearchAuthorType,
    json_name: "authorTypes",
    enum: true

  field :exclude_author_types, 33,
    repeated: true,
    type: Kitsulan.Message.V1.SearchAuthorType,
    json_name: "excludeAuthorTypes",
    enum: true
end

defmodule Kitsulan.Message.V1.SearchMessagesResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.SearchMessagesResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :messages, 1, repeated: true, type: Kitsulan.Message.V1.Message
  field :users, 2, repeated: true, type: Kitsulan.Identity.V1.User
  field :members, 3, repeated: true, type: Kitsulan.Guild.V1.Member
  field :total, 4, type: :uint32
  field :total_capped, 5, type: :bool, json_name: "totalCapped"
end

defmodule Kitsulan.Message.V1.SavedMedia do
  @moduledoc """
  Личная копия файла. Ссылка только на чтение этого объекта, с ограниченным сроком.
  """

  use Protobuf,
    full_name: "kitsulan.message.v1.SavedMedia",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :user_id, 2, type: :fixed64, json_name: "userId"
  field :name, 3, type: :string
  field :alt_text, 4, type: :string, json_name: "altText"
  field :tags, 5, repeated: true, type: :string
  field :file, 6, type: Kitsulan.Message.V1.Attachment
  field :url, 7, type: :string
end

defmodule Kitsulan.Message.V1.ListSavedMediaRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.ListSavedMediaRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Message.V1.ListSavedMediaResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.ListSavedMediaResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :items, 1, repeated: true, type: Kitsulan.Message.V1.SavedMedia
end

defmodule Kitsulan.Message.V1.SaveMediaRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.SaveMediaRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  oneof :source, 0

  field :channel_id, 1, type: :fixed64, json_name: "channelId"
  field :message_id, 2, type: :fixed64, json_name: "messageId"
  field :attachment_index, 3, type: :uint32, json_name: "attachmentIndex", oneof: 0
  field :embed_index, 4, type: :uint32, json_name: "embedIndex", oneof: 0
  field :name, 5, type: :string
  field :alt_text, 6, type: :string, json_name: "altText"
  field :tags, 7, repeated: true, type: :string
  field :expected_blake3, 8, type: :bytes, json_name: "expectedBlake3"
end

defmodule Kitsulan.Message.V1.SaveMediaResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.SaveMediaResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :item, 1, type: Kitsulan.Message.V1.SavedMedia
end

defmodule Kitsulan.Message.V1.EditSavedMediaRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.EditSavedMediaRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
  field :name, 2, proto3_optional: true, type: :string
  field :alt_text, 3, proto3_optional: true, type: :string, json_name: "altText"
  field :tags, 4, repeated: true, type: :string
  field :replace_tags, 5, type: :bool, json_name: "replaceTags"
end

defmodule Kitsulan.Message.V1.EditSavedMediaResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.EditSavedMediaResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :item, 1, type: Kitsulan.Message.V1.SavedMedia
end

defmodule Kitsulan.Message.V1.DeleteSavedMediaRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.DeleteSavedMediaRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :fixed64
end

defmodule Kitsulan.Message.V1.DeleteSavedMediaResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.DeleteSavedMediaResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Message.V1.GifProvider do
  use Protobuf,
    full_name: "kitsulan.message.v1.GifProvider",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :string
  field :name, 2, type: :string
  field :client_key, 3, type: :string, json_name: "clientKey"
end

defmodule Kitsulan.Message.V1.ListGifProvidersRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.ListGifProvidersRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3
end

defmodule Kitsulan.Message.V1.ListGifProvidersResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.ListGifProvidersResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :providers, 1, repeated: true, type: Kitsulan.Message.V1.GifProvider
end

defmodule Kitsulan.Message.V1.SearchGifsRequest do
  use Protobuf,
    full_name: "kitsulan.message.v1.SearchGifsRequest",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :provider, 1, type: :string
  field :query, 2, type: :string
  field :locale, 3, type: :string
end

defmodule Kitsulan.Message.V1.GifResult do
  use Protobuf,
    full_name: "kitsulan.message.v1.GifResult",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :id, 1, type: :string
  field :title, 2, type: :string
  field :url, 3, type: :string
  field :preview, 4, type: :string
  field :width, 5, type: :uint32
  field :height, 6, type: :uint32
end

defmodule Kitsulan.Message.V1.SearchGifsResponse do
  use Protobuf,
    full_name: "kitsulan.message.v1.SearchGifsResponse",
    protoc_gen_elixir_version: "0.17.1",
    syntax: :proto3

  field :gifs, 1, repeated: true, type: Kitsulan.Message.V1.GifResult
end
