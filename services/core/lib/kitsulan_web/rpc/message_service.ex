defmodule KitsulanWeb.Rpc.MessageService do
  @moduledoc "Вызовы `kitsulan.message.v1.MessageService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.message.v1.MessageService"

  alias Kitsulan.{Error, Files, Instance, Messages, Repo}
  alias Kitsulan.Files.{Holds, Placement}
  alias Kitsulan.Messages.{Forward, Inbox, SavedMedia}
  alias Kitsulan.Message.V1, as: V1
  alias KitsulanWeb.Connect
  alias KitsulanWeb.Rpc.Proto

  # Повтор по HTTP — с Idempotency-Key; по шлюзу — мутацией с id (Ш5.3г).
  rpc "SendMessage", V1.SendMessageRequest, V1.SendMessageResponse,
    idempotency_key: true,
    limit: :messages

  rpc "CreateForumPost", V1.CreateForumPostRequest, V1.CreateForumPostResponse,
    idempotency_key: true,
    limit: :messages

  rpc "EditMessage", V1.EditMessageRequest, V1.EditMessageResponse

  rpc "DeleteMyMessages", V1.DeleteMyMessagesRequest, V1.DeleteMyMessagesResponse,
    idempotency_key: true

  rpc "ClearChannelMessages", V1.ClearChannelMessagesRequest, V1.ClearChannelMessagesResponse,
    idempotency_key: true

  rpc "DeleteMessages", V1.DeleteMessagesRequest, V1.DeleteMessagesResponse
  rpc "GetHistory", V1.GetHistoryRequest, V1.GetHistoryResponse
  rpc "GetHistories", V1.GetHistoriesRequest, V1.GetHistoriesResponse
  rpc "GetChannelChanges", V1.GetChannelChangesRequest, V1.GetChannelChangesResponse

  # Прочитанное только растёт, ядро клиента сливает отметки канала — предел не нужен.
  rpc "AckRead", V1.AckReadRequest, V1.AckReadResponse, limit: :none

  rpc "GetMessageRevisions",
      V1.GetMessageRevisionsRequest,
      V1.GetMessageRevisionsResponse

  rpc "AddReaction", V1.AddReactionRequest, V1.AddReactionResponse
  rpc "RemoveReaction", V1.RemoveReactionRequest, V1.RemoveReactionResponse
  rpc "GetReactionUsers", V1.GetReactionUsersRequest, V1.GetReactionUsersResponse
  rpc "ClearReactions", V1.ClearReactionsRequest, V1.ClearReactionsResponse
  rpc "PinMessage", V1.PinMessageRequest, V1.PinMessageResponse
  rpc "UnpinMessage", V1.UnpinMessageRequest, V1.UnpinMessageResponse
  rpc "GetBookmarkIds", V1.GetBookmarkIdsRequest, V1.GetBookmarkIdsResponse
  rpc "GetBookmarks", V1.GetBookmarksRequest, V1.GetBookmarksResponse
  rpc "SetBookmark", V1.SetBookmarkRequest, V1.SetBookmarkResponse
  rpc "GetRecentMentions", V1.GetRecentMentionsRequest, V1.GetRecentMentionsResponse
  rpc "DismissMentions", V1.DismissMentionsRequest, V1.DismissMentionsResponse
  rpc "GetPinnedMessages", V1.GetPinnedMessagesRequest, V1.GetPinnedMessagesResponse
  rpc "SearchMessages", V1.SearchMessagesRequest, V1.SearchMessagesResponse
  rpc "SuppressEmbeds", V1.SuppressEmbedsRequest, V1.SuppressEmbedsResponse
  rpc "EditAttachment", V1.EditAttachmentRequest, V1.EditAttachmentResponse
  rpc "DeleteAttachment", V1.DeleteAttachmentRequest, V1.DeleteAttachmentResponse

  # Закреп на узле (Ш6г, Р229) — только администратору инстанса.
  rpc "PinAttachmentToNode", V1.PinAttachmentToNodeRequest, V1.PinAttachmentToNodeResponse,
    auth: :admin

  # Вложения (Ш6а): паспорт загрузки и билет на скачивание — без побочных действий.
  rpc "RequestAttachmentUpload",
      V1.RequestAttachmentUploadRequest,
      V1.RequestAttachmentUploadResponse

  rpc "GetAttachmentTicket", V1.GetAttachmentTicketRequest, V1.GetAttachmentTicketResponse

  rpc "ListSwarmPasses", V1.ListSwarmPassesRequest, V1.ListSwarmPassesResponse
  rpc "RevokeSwarmPass", V1.RevokeSwarmPassRequest, V1.RevokeSwarmPassResponse
  rpc "RevokeSwarmPasses", V1.RevokeSwarmPassesRequest, V1.RevokeSwarmPassesResponse

  rpc "GetAttachmentSwarmPass",
      V1.GetAttachmentSwarmPassRequest,
      V1.GetAttachmentSwarmPassResponse

  # Новостные каналы (Р359): опубликовать подписчикам.
  rpc "PublishMessage", V1.PublishMessageRequest, V1.PublishMessageResponse

  rpc "ListSavedMedia", V1.ListSavedMediaRequest, V1.ListSavedMediaResponse
  rpc "SaveMedia", V1.SaveMediaRequest, V1.SaveMediaResponse
  rpc "EditSavedMedia", V1.EditSavedMediaRequest, V1.EditSavedMediaResponse
  rpc "DeleteSavedMedia", V1.DeleteSavedMediaRequest, V1.DeleteSavedMediaResponse
  rpc "ListGifProviders", V1.ListGifProvidersRequest, V1.ListGifProvidersResponse, limit: :none
  rpc "SearchGifs", V1.SearchGifsRequest, V1.SearchGifsResponse, limit: :none

  def list_saved_media(_, ctx) do
    {:ok, %V1.ListSavedMediaResponse{items: Enum.map(SavedMedia.list(ctx.user.id), &media/1)}}
  end

  def save_media(r, ctx) do
    with {:ok, row} <- SavedMedia.save(ctx.user, r),
         do: {:ok, %V1.SaveMediaResponse{item: media(row)}}
  end

  def edit_saved_media(r, ctx) do
    with {:ok, row} <- SavedMedia.edit(ctx.user.id, r),
         do: {:ok, %V1.EditSavedMediaResponse{item: media(row)}}
  end

  def delete_saved_media(r, ctx) do
    with {:ok, _} <- SavedMedia.delete(ctx.user.id, r.id),
         do: {:ok, %V1.DeleteSavedMediaResponse{}}
  end

  defp media(row) do
    %V1.SavedMedia{
      id: row.id,
      user_id: row.user_id,
      name: row.name,
      alt_text: row.alt_text,
      tags: row.tags,
      file: Proto.attachment(row.file),
      url: Files.saved_url(row.user_id, row.file)
    }
  end

  def list_gif_providers(_, _) do
    {:ok,
     %V1.ListGifProvidersResponse{
       providers: Enum.map(Kitsulan.Gifs.providers(), &struct!(V1.GifProvider, &1))
     }}
  end

  def search_gifs(r, ctx) do
    with :ok <-
           KitsulanWeb.Rpc.Limits.check(
             :gif_search,
             ctx.remote_ip,
             Integer.to_string(ctx.user.id)
           ),
         {:ok, gifs} <- Kitsulan.Gifs.search(r.provider, r.query, r.locale) do
      {:ok, %V1.SearchGifsResponse{gifs: Enum.map(gifs, &struct!(V1.GifResult, &1))}}
    end
  end

  def publish_message(%V1.PublishMessageRequest{} = r, ctx) do
    with {:ok, result} <- Kitsulan.News.publish(ctx.user.id, r.channel_id, r.message_id) do
      {:ok,
       %V1.PublishMessageResponse{
         pts: result.pts,
         message: response_message(result.message, result.guild_id, ctx.user.id, result)
       }}
    end
  end

  def request_attachment_upload(%V1.RequestAttachmentUploadRequest{} = r, ctx) do
    max = Instance.limits().max_attachment_bytes

    cond do
      r.size_bytes == 0 ->
        {:error, Error.invalid("size_bytes", "пустой файл", reason: :required)}

      r.size_bytes > max ->
        {:error,
         Error.new(:limit_exceeded, "файл больше #{max} байтов",
           reason: :file_too_large,
           params: %{max: max}
         )}

      true ->
        with {:ok, guild_id} <- Messages.route(r.channel_id),
             :ok <-
               Messages.authorize(guild_id, ctx.user.id, r.channel_id, [
                 :view_channel,
                 :send_messages,
                 :attach_files
               ]),
             :ok <- upload_quota(ctx.user, guild_id, r.channel_id, r.size_bytes),
             {:ok, up} <-
               Files.upload(ctx.user.id, Files.namespace(guild_id, r.channel_id), r.size_bytes) do
          {:ok,
           %V1.RequestAttachmentUploadResponse{
             upload_url: up.url,
             passport: up.passport,
             max_bytes: up.max_bytes,
             expires_at_ms: up.expires_at * 1000
           }}
        end
    end
  end

  # Большой файл — в квоты человека и сообщества на узле (Ш6г), если правило размещения не вывело его
  # из квоты (Ш6е). Хеша ещё нет: файл считается новым.
  defp upload_quota(user, guild_id, channel_id, size) do
    if size >= Instance.limits().large_attachment_bytes and
         not Placement.decider(user, guild_id, channel_id).(size).outside_quota,
       do: Holds.check(user, guild_id, [{Files.namespace(guild_id, channel_id), :new, size}]),
       else: :ok
  end

  def pin_attachment_to_node(%V1.PinAttachmentToNodeRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, %{pts: pts, message: message}} <-
           Messages.pin_attachment(
             guild_id,
             ctx.user.id,
             r.channel_id,
             r.message_id,
             r.blake3,
             r.pinned
           ) do
      {:ok,
       %V1.PinAttachmentToNodeResponse{
         pts: pts,
         message: response_message(message, guild_id, ctx.user.id, message)
       }}
    end
  end

  def get_attachment_ticket(%V1.GetAttachmentTicketRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, first} <- Messages.History.floor(guild_id, ctx.user.id, r.channel_id),
         {:ok, ticket} <- attachment_ticket(guild_id, ctx.user.id, first, r) do
      {:ok,
       %V1.GetAttachmentTicketResponse{
         blob_url: ticket.url,
         passport: ticket.passport,
         expires_at_ms: ticket.expires_at * 1000
       }}
    end
  end

  defp attachment_ticket(0, user, first, r) do
    if Kitsulan.Repo.get_by(Kitsulan.Direct.Participant, channel_id: r.channel_id, user_id: user),
      do: Files.ticket(user, Files.namespace(0, r.channel_id)),
      else: scoped_ticket(0, user, first, r)
  end

  defp attachment_ticket(guild, user, first, r), do: scoped_ticket(guild, user, first, r)

  defp scoped_ticket(guild, user, first, %{blake3: <<_::256>> = hash} = r) do
    ns = Files.namespace(guild, r.channel_id)

    if Messages.History.file?(ns, r.channel_id, first, r.message_id, hash),
      do: Files.file_ticket(user, ns, hash),
      else: {:error, Error.new(:not_found, "файл не найден")}
  end

  defp scoped_ticket(_, _, _, _), do: {:error, Error.invalid("blake3", "нужен BLAKE3 файла")}

  def list_swarm_passes(r, ctx) do
    with {:ok, passes, next} <- Files.Swarm.list(ctx.user.id, r),
         do: {:ok, %V1.ListSwarmPassesResponse{passes: passes, next_resource: next}}
  end

  def revoke_swarm_pass(r, ctx) do
    with {:ok, pending} <- Files.Swarm.revoke_one(ctx.user.id, r),
         do: {:ok, %V1.RevokeSwarmPassResponse{pending: pending}}
  end

  def revoke_swarm_passes(r, ctx) do
    with {:ok, pending} <- Files.Swarm.revoke(ctx.user.id, r),
         do: {:ok, %V1.RevokeSwarmPassesResponse{pending: pending}}
  end

  def get_attachment_swarm_pass(%V1.GetAttachmentSwarmPassRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         :ok <-
           Messages.authorize(guild_id, ctx.user.id, r.channel_id, [:view_channel, :read_history]),
         {:ok, pass} <- Files.Swarm.issue(guild_id, ctx.user.id, r) do
      {:ok,
       %V1.GetAttachmentSwarmPassResponse{
         blob_url: pass.url,
         passport: pass.passport,
         expires_at_ms: pass.expires_at * 1000,
         announce_url: pass.announce_url
       }}
    end
  end

  def add_reaction(%V1.AddReactionRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, pts} <-
           Messages.add_reaction(guild_id, ctx.user.id, r.channel_id, r.message_id, r.emoji),
         do: {:ok, %V1.AddReactionResponse{pts: pts}}
  end

  def remove_reaction(%V1.RemoveReactionRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, pts} <-
           Messages.remove_reaction(
             guild_id,
             ctx.user.id,
             r.channel_id,
             r.message_id,
             r.emoji,
             r.user_id
           ),
         do: {:ok, %V1.RemoveReactionResponse{pts: pts}}
  end

  def get_reaction_users(%V1.GetReactionUsersRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, users, more} <-
           Messages.reaction_users(
             guild_id,
             ctx.user.id,
             r.channel_id,
             r.message_id,
             r.emoji,
             r.after_user_id,
             r.limit
           ) do
      {:ok, %V1.GetReactionUsersResponse{users: Enum.map(users, &Proto.user/1), has_more: more}}
    end
  end

  def clear_reactions(%V1.ClearReactionsRequest{} = r, ctx) do
    emoji = if r.emoji == "", do: nil, else: r.emoji

    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, pts} <-
           Messages.clear_reactions(guild_id, ctx.user.id, r.channel_id, r.message_id, emoji),
         do: {:ok, %V1.ClearReactionsResponse{pts: pts}}
  end

  def pin_message(%V1.PinMessageRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, pts} <- Messages.pin_message(guild_id, ctx.user.id, r.channel_id, r.message_id),
         do: {:ok, %V1.PinMessageResponse{pts: pts}}
  end

  def unpin_message(%V1.UnpinMessageRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, pts} <-
           Messages.unpin_message(guild_id, ctx.user.id, r.channel_id, r.message_id),
         do: {:ok, %V1.UnpinMessageResponse{pts: pts}}
  end

  def suppress_embeds(%V1.SuppressEmbedsRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, %{pts: pts, message: message}} <-
           Messages.suppress_embeds(
             guild_id,
             ctx.user.id,
             r.channel_id,
             r.message_id,
             r.suppressed
           ) do
      {:ok,
       %V1.SuppressEmbedsResponse{
         pts: pts,
         message: response_message(message, guild_id, ctx.user.id, message)
       }}
    end
  end

  def edit_attachment(%V1.EditAttachmentRequest{} = r, ctx) do
    changes = %{spoiler: r.spoiler, description: r.description}

    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, %{pts: pts, message: message}} <-
           Messages.edit_attachment(
             guild_id,
             ctx.user.id,
             r.channel_id,
             r.message_id,
             r.index,
             r.blake3,
             changes
           ) do
      {:ok,
       %V1.EditAttachmentResponse{
         pts: pts,
         message: response_message(message, guild_id, ctx.user.id, message)
       }}
    end
  end

  def delete_attachment(%V1.DeleteAttachmentRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, %{pts: pts, message: message, deleted: deleted}} <-
           Messages.delete_attachment(
             guild_id,
             ctx.user.id,
             r.channel_id,
             r.message_id,
             r.index,
             r.blake3
           ) do
      {:ok,
       %V1.DeleteAttachmentResponse{
         pts: pts,
         deleted: deleted,
         message: message && response_message(message, guild_id, ctx.user.id, message)
       }}
    end
  end

  def set_bookmark(%V1.SetBookmarkRequest{} = r, ctx) do
    result =
      if r.saved,
        do: Inbox.save(ctx.user.id, r.channel_id, r.message_id),
        else: Inbox.remove(ctx.user.id, r.message_id)

    with {:ok, :ok} <- result do
      Inbox.changed(ctx.user.id, true, [])
      {:ok, %V1.SetBookmarkResponse{}}
    end
  end

  def get_bookmark_ids(%V1.GetBookmarkIdsRequest{}, ctx) do
    {:ok, %V1.GetBookmarkIdsResponse{message_ids: Inbox.ids(ctx.user.id)}}
  end

  def get_bookmarks(%V1.GetBookmarksRequest{} = r, ctx) do
    page = Inbox.bookmarks(ctx.user.id, r)

    {:ok,
     %V1.GetBookmarksResponse{
       entries: inbox_entries(page, ctx.user.id),
       users: Enum.map(page.users, &Proto.user/1)
     }}
  end

  def get_recent_mentions(%V1.GetRecentMentionsRequest{} = r, ctx) do
    page = Inbox.mentions(ctx.user.id, r)
    entries = Enum.filter(inbox_entries(page, ctx.user.id), & &1.message)

    {:ok,
     %V1.GetRecentMentionsResponse{entries: entries, users: Enum.map(page.users, &Proto.user/1)}}
  end

  defp inbox_entries(page, viewer) do
    Enum.map(page.entries, fn e ->
      %V1.InboxEntry{
        channel_id: e.channel_id,
        message_id: e.message_id,
        message: e.message && Proto.message(e.message, e.guild, viewer, page.replies),
        members: Enum.map(e.members, &Proto.member/1)
      }
    end)
  end

  def dismiss_mentions(%V1.DismissMentionsRequest{} = r, ctx) do
    :ok = Inbox.dismiss(ctx.user.id, r.message_ids)
    {:ok, %V1.DismissMentionsResponse{}}
  end

  def get_pinned_messages(%V1.GetPinnedMessagesRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, page} <- Messages.pinned(guild_id, ctx.user.id, r.channel_id) do
      {:ok,
       %V1.GetPinnedMessagesResponse{
         messages:
           Enum.map(page.messages, &Proto.message(&1, guild_id, ctx.user.id, page.replies)),
         users: Enum.map(page.users, &Proto.user/1),
         members: Enum.map(page.members, &Proto.member/1),
         state: Proto.channel_state(page.state, guild_id)
       }}
    end
  end

  def get_message_revisions(%V1.GetMessageRevisionsRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, revisions} <-
           Messages.revisions(guild_id, ctx.user.id, r.channel_id, r.message_id) do
      {:ok,
       %V1.GetMessageRevisionsResponse{
         revisions:
           for(
             rev <- revisions,
             do: %V1.MessageRevision{
               content: rev.content,
               created_at_ms: Proto.to_ms(rev.created_at)
             }
           )
       }}
    end
  end

  # Ссылки на вложения ставятся до процесса гильдии: сетевой запрос в Kitsunebi
  # не должен задерживать её команды. Отправка не удалась — ссылки снимаются
  # через очередь (Р205).
  def send_message(%V1.SendMessageRequest{forward: %V1.ForwardRef{} = forward} = r, ctx) do
    with :ok <- forward_alone(r),
         {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, prepared} <-
           Forward.prepare(ctx.user.id, forward_ref(forward), guild_id, r.channel_id),
         {:ok, attachments} <- attach(prepared.files, ctx.user, guild_id, r.channel_id),
         :ok <- send_quota(ctx.user, guild_id, attachments),
         {:ok, snapshot, images} <-
           prepared.forward
           |> Forward.copy_images(Files.namespace(guild_id, r.channel_id))
           |> release_on_error(attachments) do
      attrs = %{
        content: "",
        nonce: r.nonce,
        reply_to_id: 0,
        attachments: attachments,
        stickers: [],
        notification_nsfw: r.notification_nsfw or prepared.notification_nsfw,
        forward: snapshot
      }

      deliver(guild_id, ctx, r.channel_id, attrs, attachments ++ images)
    end
  end

  def send_message(%V1.SendMessageRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, attrs} <- prepare_message(r, ctx.user, guild_id) do
      deliver(
        guild_id,
        ctx,
        r.channel_id,
        Map.merge(attrs, %{
          reply_to_id: r.reply_to_id,
          notification_nsfw: r.notification_nsfw,
          mention_reply_author: r.mention_reply_author
        }),
        attrs.attachments
      )
    end
  end

  def create_forum_post(%V1.CreateForumPostRequest{} = r, ctx) do
    needed =
      if r.attachments == [],
        do: [:view_channel, :send_messages],
        else: [:view_channel, :send_messages, :attach_files]

    with {:ok, guild_id} <- Messages.route(r.channel_id),
         true <- guild_id != 0,
         :ok <- Messages.authorize(guild_id, ctx.user.id, r.channel_id, needed),
         {:ok, starter} <- prepare_message(r, ctx.user, guild_id),
         attrs = %{
           name: r.name,
           applied_tags: r.applied_tags,
           auto_archive_minutes: r.auto_archive_minutes,
           starter:
             Map.put(
               starter,
               :checks,
               Kitsulan.Guilds.MediaFilter.prepare(
                 guild_id,
                 r.channel_id,
                 ctx.user.id,
                 starter.attachments,
                 []
               )
             )
         },
         {:ok, result} <-
           Kitsulan.Threads.create(ctx.user.id, r.channel_id, attrs)
           |> release_on_error(starter.attachments) do
      Kitsulan.Messages.Embeds.schedule(guild_id, result.message)

      {:ok,
       %V1.CreateForumPostResponse{
         thread: Proto.thread(result.view),
         message: Proto.message(result.message, guild_id, ctx.user.id, result.replies),
         pts: result.pts
       }}
    else
      false -> {:error, Error.invalid("channel_id", "нужен форум или медиаканал")}
      error -> error
    end
  end

  defp prepare_message(r, user, guild_id) do
    refs =
      for a <- r.attachments,
          do: %{
            blake3: a.blake3,
            name: a.file_name,
            spoiler: a.spoiler,
            sensitive: a.sensitive,
            description: a.description
          }

    with {:ok, saved} <-
           SavedMedia.for_send(user.id, Map.get(r, :saved_media_id, 0), guild_id, r.channel_id),
         {:ok, stickers} <- Kitsulan.Guilds.Stickers.for_message(user.id, r.sticker_ids),
         {:ok, attachments} <- attach(refs ++ saved, user, guild_id, r.channel_id),
         :ok <- send_quota(user, guild_id, attachments) do
      {:ok,
       %{
         content: r.content,
         nonce: r.nonce,
         reply_to_id: 0,
         attachments: attachments,
         stickers: stickers
       }}
    end
  end

  # `files` — на что ядро уже поставило ссылки: отправка не удалась — снимаются.
  defp deliver(guild_id, ctx, channel_id, attrs, files) do
    case Messages.send_message(guild_id, ctx.user.id, channel_id, attrs) do
      {:ok, %{message: message, pts: pts} = result} ->
        {:ok,
         %V1.SendMessageResponse{
           message: response_message(message, guild_id, ctx.user.id, result),
           pts: pts
         }}

      {:error, _} = error ->
        if files != [], do: Repo.transaction(fn -> Files.release!(files) end)
        error
    end
  end

  # Пересылка (Р351) — только снимок: комментарий к ней — отдельным сообщением.
  defp forward_alone(r) do
    if String.trim(r.content) == "" and r.attachments == [] and r.sticker_ids == [] and
         r.reply_to_id == 0 and r.saved_media_id == 0,
       do: :ok,
       else:
         {:error,
          Error.invalid("forward", "с пересылкой нет текста, вложений, стикеров и ответа")}
  end

  defp forward_ref(%V1.ForwardRef{} = f),
    do: %{
      channel_id: f.channel_id,
      message_id: f.message_id,
      attachment_indices: f.attachment_indices,
      embed_urls: f.embed_urls
    }

  defp release_on_error({:error, _} = error, attachments) do
    if attachments != [], do: Repo.transaction(fn -> Files.release!(attachments) end)
    error
  end

  defp release_on_error(ok, _attachments), do: ok

  # Без вложений — ни лимитов, ни правил размещения (Р311: ни чтения, ни вызова процесса сообщества).
  defp attach([], _user, _guild_id, _channel_id), do: {:ok, []}

  defp attach(refs, user, guild_id, channel_id) do
    limits = Instance.limits()

    Files.attach(
      Files.namespace(guild_id, channel_id),
      refs,
      limits.max_attachments_per_message,
      %{
        large: limits.large_attachment_bytes,
        decide: Placement.decider(user, guild_id, channel_id)
      }
    )
  end

  # Большие файлы сообщения — в квоты (Ш6г): тот же файл, что узел уже держит, места не занимает.
  # Не влезли — ссылки на все файлы сообщения снимаются.
  defp send_quota(user, guild_id, attachments) do
    held =
      for %{"node_until" => until} = file <- attachments,
          is_integer(until) and file["outside_quota"] != true,
          do: {file["ns"], Base.decode16!(file["blake3"], case: :lower), file["size"]}

    case Holds.check(user, guild_id, held) do
      :ok ->
        :ok

      error ->
        Repo.transaction(fn -> Files.release!(attachments) end)
        error
    end
  end

  # Пересказ сообщения, на которое ответили: без него ответ команды выглядит ответом на удалённое.
  # Процесс сообщества уже собрал его для события; личный канал — читаем.
  defp response_message(message, guild, user, result) do
    if message.reply_to_id &&
         Messages.History.authorize(guild, user, message.channel_id, message.reply_to_id) != :ok do
      Proto.message(%{message | reply_to_id: nil}, guild, user, %{})
    else
      Proto.message(message, guild, user, replies(result))
    end
  end

  defp replies(%Messages.Message{} = message), do: Messages.Store.replies([message])
  defp replies(%{replies: replies}), do: replies
  defp replies(%{message: message}), do: Messages.Store.replies([message])

  def edit_message(%V1.EditMessageRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, result} <-
           Messages.edit_message(
             guild_id,
             ctx.user.id,
             r.channel_id,
             r.message_id,
             r.content,
             r.issued_at_ms
           ) do
      {:ok,
       %V1.EditMessageResponse{
         message: response_message(result.message, guild_id, ctx.user.id, result),
         pts: result.pts,
         applied: result.applied
       }}
    end
  end

  def delete_my_messages(r, ctx) do
    with :ok <- Messages.Bulk.request(ctx.user.id, r.scope),
         do: {:ok, %V1.DeleteMyMessagesResponse{}}
  end

  def clear_channel_messages(r, ctx) do
    with {:ok, page} <- Messages.Bulk.clear(ctx.user.id, r),
         do: {:ok, struct!(V1.ClearChannelMessagesResponse, page)}
  end

  def delete_messages(%V1.DeleteMessagesRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, pts} <-
           Messages.delete_messages(guild_id, ctx.user.id, r.channel_id, r.message_ids) do
      {:ok, %V1.DeleteMessagesResponse{pts: pts}}
    end
  end

  def get_history(%V1.GetHistoryRequest{visiting: true} = r, ctx) do
    with {:ok, id} <- Messages.route(r.channel_id),
         {:ok, page} <- Messages.visit_history(id, ctx.user.id, r.channel_id, r.anchor, r.limit) do
      {:ok,
       %V1.GetHistoryResponse{
         messages: Enum.map(page.messages, &Proto.message(&1, id, ctx.user.id, %{})),
         users: Enum.map(page.users, &Proto.user/1),
         has_older: page.has_older,
         has_newer: page.has_newer
       }}
    end
  end

  def get_history(%V1.GetHistoryRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, page} <- Messages.history(guild_id, ctx.user.id, r.channel_id, r.anchor, r.limit) do
      {:ok,
       %V1.GetHistoryResponse{
         messages:
           Enum.map(page.messages, &Proto.message(&1, guild_id, ctx.user.id, page.replies)),
         users: Enum.map(page.users, &Proto.user/1),
         members: Enum.map(page.members, &Proto.member/1),
         has_older: page.has_older,
         has_newer: page.has_newer,
         state: Proto.channel_state(page.state, guild_id),
         last_read_message_id:
           if(r.include_read_cursor,
             do: Messages.ReadStates.cursor(ctx.user.id, r.channel_id),
             else: 0
           ),
         thread_starter:
           page.thread_starter &&
             Proto.message(page.thread_starter, guild_id, ctx.user.id, page.replies)
       }}
    end
  end

  @search_scopes %{
    SEARCH_SCOPE_GUILD: :guild,
    SEARCH_SCOPE_DIRECT: :direct,
    SEARCH_SCOPE_GUILDS: :guilds,
    SEARCH_SCOPE_ALL: :all
  }

  @search_has %{
    SEARCH_HAS_FILE: :file,
    SEARCH_HAS_IMAGE: :image,
    SEARCH_HAS_VIDEO: :video,
    SEARCH_HAS_SOUND: :sound,
    SEARCH_HAS_STICKER: :sticker,
    SEARCH_HAS_EMBED: :embed,
    SEARCH_HAS_LINK: :link
  }

  # Вид превью — как в колонке `embeds` (`Kitsulan.Messages.Embeds`).
  @search_embed_kinds %{
    EMBED_KIND_LINK: "link",
    EMBED_KIND_ARTICLE: "article",
    EMBED_KIND_IMAGE: "image"
  }

  # Поиск (Р309): сообщество каждого сообщения — из ответа, люди — один раз.
  def search_messages(%V1.SearchMessagesRequest{} = r, ctx) do
    has = &for(value <- &1, kind = @search_has[value], do: kind)
    embed_kinds = &for(value <- &1, kind = @search_embed_kinds[value], do: kind)

    request = %{
      scope: Map.get(@search_scopes, r.scope, :channels),
      guild_id: r.guild_id,
      channel_ids: r.channel_ids,
      exclude_channel_ids: r.exclude_channel_ids,
      text: r.text,
      phrases: r.phrases,
      author_types: r.author_types,
      exclude_author_types: r.exclude_author_types,
      author_ids: r.author_ids,
      exclude_author_ids: r.exclude_author_ids,
      mention_user_ids: r.mention_user_ids,
      exclude_mention_user_ids: r.exclude_mention_user_ids,
      mention_everyone: r.mention_everyone,
      pinned: r.pinned,
      has: has.(r.has),
      exclude_has: has.(r.exclude_has),
      link_hosts: r.link_hosts,
      exclude_link_hosts: r.exclude_link_hosts,
      filenames: r.filenames,
      exclude_filenames: r.exclude_filenames,
      extensions: r.extensions,
      exclude_extensions: r.exclude_extensions,
      embed_kinds: embed_kinds.(r.embed_kinds),
      exclude_embed_kinds: embed_kinds.(r.exclude_embed_kinds),
      embed_sites: r.embed_sites,
      exclude_embed_sites: r.exclude_embed_sites,
      min_id: r.min_id,
      max_id: r.max_id,
      sort: if(r.sort == :SEARCH_SORT_RELEVANCE, do: :relevance, else: :time),
      ascending: r.ascending,
      include_nsfw: r.include_nsfw,
      page: r.page,
      limit: r.limit
    }

    with {:ok, found} <- Kitsulan.Messages.Search.search(ctx.user.id, request) do
      {:ok,
       %V1.SearchMessagesResponse{
         messages:
           Enum.map(
             found.messages,
             &Proto.message(
               &1,
               Map.fetch!(found.guilds, &1.channel_id),
               ctx.user.id,
               found.replies
             )
           ),
         users: Enum.map(found.users, &Proto.user/1),
         members: Enum.map(found.members, &Proto.member/1),
         total: found.total,
         total_capped: found.capped
       }}
    end
  end

  # Отказ по каналу — в его записи; люди всех каналов — один раз.
  def get_histories(%V1.GetHistoriesRequest{} = r, ctx) do
    viewer = ctx.user.id
    requests = Enum.map(r.requests, &{&1.channel_id, &1.anchor, &1.limit})

    with {:ok, results} <- Messages.histories(viewer, requests) do
      pages = for {:ok, {_guild_id, page}} <- results, do: page

      {:ok,
       %V1.GetHistoriesResponse{
         channels: Enum.zip_with(requests, results, &channel_history(&1, &2, viewer)),
         users:
           pages |> Enum.flat_map(& &1.users) |> Enum.uniq_by(& &1.id) |> Enum.map(&Proto.user/1),
         members:
           pages
           |> Enum.flat_map(& &1.members)
           |> Enum.uniq_by(&{&1.guild_id, &1.user_id})
           |> Enum.map(&Proto.member/1)
       }}
    end
  end

  defp channel_history({channel_id, _anchor, _limit}, {:error, %Error{} = error}, _viewer),
    do: %V1.ChannelHistory{channel_id: channel_id, result: {:error, Connect.error_proto(error)}}

  defp channel_history({channel_id, _anchor, _limit}, {:ok, {guild_id, page}}, viewer) do
    %V1.ChannelHistory{
      channel_id: channel_id,
      result:
        {:page,
         %V1.HistoryPage{
           messages: Enum.map(page.messages, &Proto.message(&1, guild_id, viewer, page.replies)),
           has_older: page.has_older,
           has_newer: page.has_newer,
           state: Proto.channel_state(page.state, guild_id)
         }}
    }
  end

  def get_channel_changes(%V1.GetChannelChangesRequest{} = r, ctx) do
    viewer = ctx.user.id

    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, result} <-
           Messages.changes(guild_id, viewer, r.channel_id, r.since_pts, r.limit, r.max_lag) do
      {:ok, %V1.GetChannelChangesResponse{result: wire_changes(result, guild_id, viewer)}}
    end
  end

  def ack_read(%V1.AckReadRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, view} <- Messages.ack_read(guild_id, ctx.user.id, r.channel_id, r.message_id) do
      {:ok, %V1.AckReadResponse{read_state: Proto.read_state(view)}}
    end
  end

  defp wire_changes({:changes, batch}, guild_id, viewer) do
    changes =
      Enum.map(batch.changes, fn
        {pts, {:upserted, message}} ->
          %V1.ChannelChange{
            pts: pts,
            kind: {:upserted, Proto.message(message, guild_id, viewer, batch.replies)}
          }

        {pts, {:deleted, ids}} ->
          %V1.ChannelChange{pts: pts, kind: {:deleted, %V1.DeletedMessages{message_ids: ids}}}
      end)

    {:changes,
     %V1.ChannelChanges{
       changes: changes,
       users: Enum.map(batch.users, &Proto.user/1),
       members: Enum.map(batch.members, &Proto.member/1),
       pts: batch.pts,
       has_more: batch.has_more
     }}
  end

  defp wire_changes({:too_long, batch}, guild_id, viewer) do
    {:too_long,
     %V1.ChannelTooLong{
       messages: Enum.map(batch.messages, &Proto.message(&1, guild_id, viewer, batch.replies)),
       users: Enum.map(batch.users, &Proto.user/1),
       members: Enum.map(batch.members, &Proto.member/1),
       pts: batch.state.pts
     }}
  end
end
