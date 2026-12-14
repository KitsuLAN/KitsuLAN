defmodule KitsulanWeb.Rpc.ThreadService do
  @moduledoc "Вызовы `kitsulan.thread.v1.ThreadService` — ветки (Р360)."

  use KitsulanWeb.Connect.Service, name: "kitsulan.thread.v1.ThreadService"

  alias Kitsulan.Thread.V1, as: V1
  alias Kitsulan.Threads
  alias KitsulanWeb.Rpc.Proto

  # Создание — как отправка сообщения; участники — как остальные изменения.
  rpc "CreateThread", V1.CreateThreadRequest, V1.CreateThreadResponse, limit: :messages
  rpc "GetThread", V1.GetThreadRequest, V1.GetThreadResponse
  rpc "JoinThread", V1.JoinThreadRequest, V1.JoinThreadResponse, limit: :changes
  rpc "LeaveThread", V1.LeaveThreadRequest, V1.LeaveThreadResponse, limit: :changes
  rpc "AddThreadMember", V1.AddThreadMemberRequest, V1.AddThreadMemberResponse, limit: :changes

  rpc "RemoveThreadMember",
      V1.RemoveThreadMemberRequest,
      V1.RemoveThreadMemberResponse,
      limit: :changes

  rpc "UpdateThread", V1.UpdateThreadRequest, V1.UpdateThreadResponse, limit: :changes
  rpc "DeleteThread", V1.DeleteThreadRequest, V1.DeleteThreadResponse, limit: :changes
  rpc "ListArchivedThreads", V1.ListArchivedThreadsRequest, V1.ListArchivedThreadsResponse

  rpc "UpdateThreadMemberSettings",
      V1.UpdateThreadMemberSettingsRequest,
      V1.UpdateThreadMemberSettingsResponse,
      limit: :changes

  rpc "GetForumUnreads", V1.GetForumUnreadsRequest, V1.GetForumUnreadsResponse
  rpc "SearchThreads", V1.SearchThreadsRequest, V1.SearchThreadsResponse

  def create_thread(%V1.CreateThreadRequest{} = r, ctx) do
    attrs = %{
      message_id: r.message_id,
      name: r.name,
      kind: kind(r.kind),
      auto_archive_minutes: r.auto_archive_minutes,
      slowmode_ms: r.slowmode_ms,
      invitable: r.invitable
    }

    with {:ok, view} <- Threads.create(ctx.user.id, r.channel_id, attrs),
         do: {:ok, %V1.CreateThreadResponse{thread: Proto.thread(view)}}
  end

  def get_thread(%V1.GetThreadRequest{} = r, ctx) do
    with {:ok, view} <- Threads.get(ctx.user.id, r.thread_id),
         do: {:ok, %V1.GetThreadResponse{thread: Proto.thread(view)}}
  end

  def join_thread(%V1.JoinThreadRequest{} = r, ctx) do
    with {:ok, :ok} <- Threads.join(ctx.user.id, r.thread_id),
         do: {:ok, %V1.JoinThreadResponse{}}
  end

  def leave_thread(%V1.LeaveThreadRequest{} = r, ctx) do
    with {:ok, :ok} <- Threads.leave(ctx.user.id, r.thread_id),
         do: {:ok, %V1.LeaveThreadResponse{}}
  end

  def add_thread_member(%V1.AddThreadMemberRequest{} = r, ctx) do
    with {:ok, :ok} <- Threads.add_member(ctx.user.id, r.thread_id, r.user_id),
         do: {:ok, %V1.AddThreadMemberResponse{}}
  end

  def remove_thread_member(%V1.RemoveThreadMemberRequest{} = r, ctx) do
    with {:ok, :ok} <- Threads.remove_member(ctx.user.id, r.thread_id, r.user_id),
         do: {:ok, %V1.RemoveThreadMemberResponse{}}
  end

  def update_thread(%V1.UpdateThreadRequest{} = r, ctx) do
    changes = %{
      name: r.name,
      archived: r.archived,
      locked: r.locked,
      auto_archive_minutes: r.auto_archive_minutes,
      slowmode_ms: r.slowmode_ms,
      invitable: r.invitable,
      applied_tags: r.applied_tags && r.applied_tags.ids,
      pinned: r.pinned
    }

    with {:ok, view} <- Threads.update(ctx.user.id, r.thread_id, changes),
         do: {:ok, %V1.UpdateThreadResponse{thread: Proto.thread(view)}}
  end

  def delete_thread(%V1.DeleteThreadRequest{} = r, ctx) do
    with {:ok, :ok} <- Threads.delete(ctx.user.id, r.thread_id),
         do: {:ok, %V1.DeleteThreadResponse{}}
  end

  @scopes %{
    ARCHIVED_SCOPE_PUBLIC: :public,
    ARCHIVED_SCOPE_PRIVATE: :private,
    ARCHIVED_SCOPE_JOINED_PRIVATE: :joined_private
  }

  def list_archived_threads(%V1.ListArchivedThreadsRequest{} = r, ctx) do
    with {:ok, scope} <- scope(r.scope),
         {:ok, page} <-
           Threads.list_archived(
             ctx.user.id,
             r.channel_id,
             scope,
             r.before_ms,
             r.before_thread_id,
             r.limit
           ) do
      {:ok,
       %V1.ListArchivedThreadsResponse{
         threads: Enum.map(page.threads, &Proto.thread/1),
         has_more: page.has_more
       }}
    end
  end

  def update_thread_member_settings(%V1.UpdateThreadMemberSettingsRequest{} = r, ctx) do
    changes = %{
      notify: r.notify && notify(r.notify),
      muted: r.muted,
      muted_until: r.muted_until_ms && muted_until(r.muted_until_ms)
    }

    with {:ok, member} <- Threads.update_member_settings(ctx.user.id, r.thread_id, changes),
         do: {:ok, %V1.UpdateThreadMemberSettingsResponse{member: Proto.thread_member(member)}}
  end

  def get_forum_unreads(%V1.GetForumUnreadsRequest{} = r, ctx) do
    cursors = Enum.map(r.threads, &{&1.thread_id, &1.ack_message_id})

    with {:ok, counts} <- Threads.forum_unreads(ctx.user.id, r.channel_id, cursors) do
      threads = for {id, count} <- counts, do: %V1.ForumUnread{thread_id: id, count: count}
      {:ok, %V1.GetForumUnreadsResponse{threads: threads}}
    end
  end

  def search_threads(%V1.SearchThreadsRequest{} = r, ctx) do
    with {:ok, page} <-
           Threads.search(ctx.user.id, r.channel_id, %{
             name: r.name,
             archived: r.archived,
             limit: r.limit,
             offset: r.offset,
             tags: r.tags,
             match_all: r.match_all,
             sort: sort(r.sort)
           }) do
      {:ok,
       %V1.SearchThreadsResponse{
         threads: Enum.map(page.threads, &Proto.thread/1),
         has_more: page.has_more,
         total: page.total
       }}
    end
  end

  defp sort(:THREAD_SEARCH_SORT_CREATION_TIME), do: :creation
  defp sort(:THREAD_SEARCH_SORT_LAST_MESSAGE_TIME), do: :activity
  defp sort(_), do: :relevance

  defp notify(:THREAD_NOTIFY_ALL), do: :all
  defp notify(:THREAD_NOTIFY_MENTIONS), do: :mentions
  defp notify(:THREAD_NOTIFY_NONE), do: :none
  defp notify(_unspecified), do: :inherit

  # 0 — пока не снимут.
  defp muted_until(0), do: 0
  defp muted_until(ms), do: DateTime.from_unix!(ms, :millisecond)

  defp scope(value) do
    case Map.fetch(@scopes, value) do
      {:ok, scope} -> {:ok, scope}
      :error -> {:error, Kitsulan.Error.invalid("scope", "какие архивные ветки")}
    end
  end

  defp kind(:THREAD_KIND_PRIVATE), do: :private
  defp kind(:THREAD_KIND_ANNOUNCEMENT), do: :announcement
  defp kind(:THREAD_KIND_PUBLIC), do: :public
  defp kind(_unspecified), do: nil
end
