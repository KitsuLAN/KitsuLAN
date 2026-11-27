defmodule KitsulanWeb.Rpc.MessageService do
  @moduledoc "Вызовы `kitsulan.message.v1.MessageService`."

  use KitsulanWeb.Connect.Service, name: "kitsulan.message.v1.MessageService"

  alias Kitsulan.Messages
  alias Kitsulan.Message.V1, as: V1
  alias KitsulanWeb.Rpc.Proto

  # Повтор по HTTP — с Idempotency-Key; по шлюзу — мутацией с id (Ш5.3г).
  rpc "SendMessage", V1.SendMessageRequest, V1.SendMessageResponse,
    idempotency_key: true,
    limit: :messages

  rpc "EditMessage", V1.EditMessageRequest, V1.EditMessageResponse
  rpc "DeleteMessages", V1.DeleteMessagesRequest, V1.DeleteMessagesResponse
  rpc "GetHistory", V1.GetHistoryRequest, V1.GetHistoryResponse
  rpc "GetChannelChanges", V1.GetChannelChangesRequest, V1.GetChannelChangesResponse

  # Прочитанное только растёт, ядро клиента сливает отметки канала — предел не нужен.
  rpc "AckRead", V1.AckReadRequest, V1.AckReadResponse, limit: :none

  rpc "GetMessageRevisions",
      V1.GetMessageRevisionsRequest,
      V1.GetMessageRevisionsResponse

  rpc "AddReaction", V1.AddReactionRequest, V1.AddReactionResponse
  rpc "RemoveReaction", V1.RemoveReactionRequest, V1.RemoveReactionResponse
  rpc "PinMessage", V1.PinMessageRequest, V1.PinMessageResponse
  rpc "UnpinMessage", V1.UnpinMessageRequest, V1.UnpinMessageResponse
  rpc "GetPinnedMessages", V1.GetPinnedMessagesRequest, V1.GetPinnedMessagesResponse

  def add_reaction(%V1.AddReactionRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, pts} <-
           Messages.add_reaction(guild_id, ctx.user.id, r.channel_id, r.message_id, r.emoji),
         do: {:ok, %V1.AddReactionResponse{pts: pts}}
  end

  def remove_reaction(%V1.RemoveReactionRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, pts} <-
           Messages.remove_reaction(guild_id, ctx.user.id, r.channel_id, r.message_id, r.emoji),
         do: {:ok, %V1.RemoveReactionResponse{pts: pts}}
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

  def send_message(%V1.SendMessageRequest{} = r, ctx) do
    attrs = %{content: r.content, nonce: r.nonce, reply_to_id: r.reply_to_id}

    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, %{message: message, pts: pts}} <-
           Messages.send_message(guild_id, ctx.user.id, r.channel_id, attrs) do
      {:ok,
       %V1.SendMessageResponse{
         message: Proto.message(message, guild_id, ctx.user.id, %{}),
         pts: pts
       }}
    end
  end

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
         message: Proto.message(result.message, guild_id, ctx.user.id, %{}),
         pts: result.pts,
         applied: result.applied
       }}
    end
  end

  def delete_messages(%V1.DeleteMessagesRequest{} = r, ctx) do
    with {:ok, guild_id} <- Messages.route(r.channel_id),
         {:ok, pts} <-
           Messages.delete_messages(guild_id, ctx.user.id, r.channel_id, r.message_ids) do
      {:ok, %V1.DeleteMessagesResponse{pts: pts}}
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
         state: Proto.channel_state(page.state, guild_id)
       }}
    end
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
