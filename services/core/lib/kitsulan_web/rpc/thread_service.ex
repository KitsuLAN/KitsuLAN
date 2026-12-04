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

  defp kind(:THREAD_KIND_PRIVATE), do: :private
  defp kind(:THREAD_KIND_ANNOUNCEMENT), do: :announcement
  defp kind(:THREAD_KIND_PUBLIC), do: :public
  defp kind(_unspecified), do: nil
end
