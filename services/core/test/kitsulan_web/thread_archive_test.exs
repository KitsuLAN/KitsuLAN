defmodule KitsulanWeb.ThreadArchiveTest do
  @moduledoc """
  Ветки (Р360), шаг 2: изменение, архив и автоархив, блокировка, архивные списки, удаление, умолчания
  канала, смена вида новостного канала.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Repo
  alias Kitsulan.Thread.V1, as: T

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"
  @threads "kitsulan.thread.v1.ThreadService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp create!(conn, token, channel_id, fields \\ []) do
    request = struct(%T.CreateThreadRequest{channel_id: channel_id, name: "ветка"}, fields)
    {:ok, %{thread: thread}} = call(conn, @threads, "CreateThread", request, token: token)
    thread
  end

  defp update(conn, token, thread_id, fields) do
    request = struct(%T.UpdateThreadRequest{thread_id: thread_id}, fields)
    call(conn, @threads, "UpdateThread", request, token: token)
  end

  defp fetch_thread(conn, token, thread_id),
    do: call(conn, @threads, "GetThread", %T.GetThreadRequest{thread_id: thread_id}, token: token)

  defp send_to(conn, token, channel_id, content) do
    request = %M.SendMessageRequest{channel_id: channel_id, content: content}
    call(conn, @messages, "SendMessage", request, token: token)
  end

  defp archived(conn, token, channel_id, scope, fields \\ []) do
    request =
      struct(%T.ListArchivedThreadsRequest{channel_id: channel_id, scope: scope}, fields)

    call(conn, @threads, "ListArchivedThreads", request, token: token)
  end

  defp active_ids(ctx) do
    {:ok, state} = Guilds.state(ctx.guild_id)
    Map.keys(state.threads)
  end

  # Ветка давно без сообщений: её отсчёт — `minutes` + 1 минуту назад, в базе и в памяти процесса.
  defp age!(ctx, thread_id, minutes) do
    past = DateTime.add(DateTime.utc_now(), -(minutes + 1) * 60, :second)

    Repo.update_all(from(t in Kitsulan.Threads.Thread, where: t.id == ^thread_id),
      set: [archived_at: past]
    )

    {:ok, :ok} =
      Guilds.Server.run(ctx.guild_id, fn state ->
        {:ok, :ok, put_in(state.threads[thread_id].archived_at, past), []}
      end)
  end

  test "имя — создателю: «ветку переименовали» в ветке; чужому — нельзя; медленный режим — модератору",
       %{conn: conn} = ctx do
    thread = create!(conn, ctx.user, ctx.public)

    assert {:ok, %{thread: renamed}} = update(conn, ctx.user, thread.thread_id, name: "новое имя")
    assert renamed.name == "новое имя"

    {:ok, page} =
      call(conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: thread.thread_id},
        token: ctx.owner
      )

    assert [%{kind: :MESSAGE_KIND_THREAD_RENAMED, thread_notice: %{name: "новое имя"}}] =
             page.messages

    other = create!(conn, ctx.owner, ctx.public)

    assert {:error, "permission_denied", _, _} =
             update(conn, ctx.user, other.thread_id, name: "моё")

    assert {:error, "permission_denied", _, _} =
             update(conn, ctx.user, thread.thread_id, slowmode_ms: 5_000)

    assert {:ok, %{thread: %{slowmode_ms: 5_000}}} =
             update(conn, ctx.owner, thread.thread_id, slowmode_ms: 5_000)

    assert {:error, "invalid_argument", _, _} =
             update(conn, ctx.user, thread.thread_id, invitable: false)
  end

  test "архив: уходит из памяти, реакции и вступление — нельзя, сообщение достаёт его оттуда",
       %{conn: conn} = ctx do
    thread = create!(conn, ctx.owner, ctx.public)
    {:ok, %{message: message}} = send_to(conn, ctx.owner, thread.thread_id, "до архива")

    assert {:ok, %{thread: %{archived: true}}} =
             update(conn, ctx.owner, thread.thread_id, archived: true)

    refute thread.thread_id in active_ids(ctx)
    assert {:ok, %{thread: %{archived: true}}} = fetch_thread(conn, ctx.user, thread.thread_id)

    # Историю архивной читать можно.
    assert {:ok, %{messages: [_]}} =
             call(
               conn,
               @messages,
               "GetHistory",
               %M.GetHistoryRequest{channel_id: thread.thread_id},
               token: ctx.user
             )

    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_THREAD_ARCHIVED}, _} =
             call(
               conn,
               @messages,
               "AddReaction",
               %M.AddReactionRequest{
                 channel_id: thread.thread_id,
                 message_id: message.message_id,
                 emoji: "👍"
               },
               token: ctx.user
             )

    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_THREAD_ARCHIVED}, _} =
             call(conn, @threads, "JoinThread", %T.JoinThreadRequest{thread_id: thread.thread_id},
               token: ctx.user
             )

    # В архиве — другие поля нельзя.
    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_THREAD_ARCHIVED}, _} =
             update(conn, ctx.owner, thread.thread_id, name: "другое")

    assert {:ok, _} = send_to(conn, ctx.user, thread.thread_id, "снова здесь")
    assert {:ok, %{thread: %{archived: false}}} = fetch_thread(conn, ctx.user, thread.thread_id)
    assert thread.thread_id in active_ids(ctx)
  end

  test "достать из архива: участнику и модератору; не участнику — нельзя", %{conn: conn} = ctx do
    thread = create!(conn, ctx.owner, ctx.public)
    {:ok, _} = update(conn, ctx.owner, thread.thread_id, archived: true)

    assert {:error, "permission_denied", _, _} =
             update(conn, ctx.user, thread.thread_id, archived: false)

    assert {:ok, %{thread: %{archived: false}}} =
             update(conn, ctx.owner, thread.thread_id, archived: false)
  end

  test "блокировка: создатель может заблокировать, снять — модератор; в заблокированной пишут модераторы",
       %{conn: conn} = ctx do
    thread = create!(conn, ctx.user, ctx.public)

    assert {:ok, %{thread: %{locked: true}}} =
             update(conn, ctx.user, thread.thread_id, locked: true)

    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_THREAD_LOCKED}, _} =
             send_to(conn, ctx.user, thread.thread_id, "можно?")

    assert {:error, "permission_denied", _, _} =
             update(conn, ctx.user, thread.thread_id, locked: false)

    assert {:ok, _} = send_to(conn, ctx.owner, thread.thread_id, "модератору можно")

    assert {:ok, %{thread: %{locked: false}}} =
             update(conn, ctx.owner, thread.thread_id, locked: false)
  end

  test "автоархив: ветка без сообщений дольше срока — в архив; свежее сообщение держит её",
       %{conn: conn} = ctx do
    quiet = create!(conn, ctx.owner, ctx.public, auto_archive_minutes: 60)
    busy = create!(conn, ctx.owner, ctx.public, auto_archive_minutes: 60)
    age!(ctx, quiet.thread_id, 60)
    age!(ctx, busy.thread_id, 60)
    {:ok, _} = send_to(conn, ctx.owner, busy.thread_id, "живая")

    assert Kitsulan.Threads.Archiver.sweep() == 1
    assert {:ok, %{thread: %{archived: true}}} = fetch_thread(conn, ctx.owner, quiet.thread_id)
    assert {:ok, %{thread: %{archived: false}}} = fetch_thread(conn, ctx.owner, busy.thread_id)
    assert Kitsulan.Threads.Archiver.sweep() == 0
  end

  test "архивные списки: публичные, все приватные — модератору, свои приватные",
       %{conn: conn} = ctx do
    [first, second] =
      for name <- ["первая", "вторая"] do
        thread = create!(conn, ctx.owner, ctx.public, name: name)
        {:ok, _} = update(conn, ctx.owner, thread.thread_id, archived: true)
        thread
      end

    mine = create!(conn, ctx.user, ctx.public, name: "моя", kind: :THREAD_KIND_PRIVATE)
    {:ok, _} = update(conn, ctx.user, mine.thread_id, archived: true)
    hidden = create!(conn, ctx.owner, ctx.public, name: "скрытая", kind: :THREAD_KIND_PRIVATE)
    {:ok, _} = update(conn, ctx.owner, hidden.thread_id, archived: true)

    {:ok, page} = archived(conn, ctx.user, ctx.public, :ARCHIVED_SCOPE_PUBLIC)
    assert Enum.map(page.threads, & &1.thread_id) == [second.thread_id, first.thread_id]
    refute page.has_more

    {:ok, page} = archived(conn, ctx.user, ctx.public, :ARCHIVED_SCOPE_PUBLIC, limit: 2)
    assert length(page.threads) == 2

    {:ok, next} =
      archived(conn, ctx.user, ctx.public, :ARCHIVED_SCOPE_PUBLIC,
        before_ms: List.last(page.threads).archived_at_ms
      )

    assert next.threads == []

    assert {:error, "permission_denied", _, _} =
             archived(conn, ctx.user, ctx.public, :ARCHIVED_SCOPE_PRIVATE)

    {:ok, all_private} = archived(conn, ctx.owner, ctx.public, :ARCHIVED_SCOPE_PRIVATE)

    assert Enum.sort(Enum.map(all_private.threads, & &1.thread_id)) ==
             Enum.sort([mine.thread_id, hidden.thread_id])

    {:ok, joined} = archived(conn, ctx.user, ctx.public, :ARCHIVED_SCOPE_JOINED_PRIVATE)
    assert [%{thread_id: id, self_member: %{user_id: user_id}}] = joined.threads
    assert id == mine.thread_id
    assert user_id == ctx.user_id
  end

  test "удаление: модератору; исходное теряет сводку, уборка стирает ветку",
       %{conn: conn} = ctx do
    source = say(conn, ctx.user, ctx.public, "исходное").message
    thread = create!(conn, ctx.user, ctx.public, message_id: source.message_id)
    say(conn, ctx.user, thread.thread_id, "внутри")

    assert {:error, "permission_denied", _, _} =
             call(
               conn,
               @threads,
               "DeleteThread",
               %T.DeleteThreadRequest{thread_id: thread.thread_id},
               token: ctx.user
             )

    assert {:ok, _} =
             call(
               conn,
               @threads,
               "DeleteThread",
               %T.DeleteThreadRequest{thread_id: thread.thread_id},
               token: ctx.owner
             )

    assert {:error, "not_found", _, _} = fetch_thread(conn, ctx.owner, thread.thread_id)
    refute thread.thread_id in active_ids(ctx)

    {:ok, page} =
      call(conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: ctx.public},
        token: ctx.user
      )

    assert %{thread: nil} = Enum.find(page.messages, &(&1.message_id == source.message_id))

    Kitsulan.Janitor.purge_deleted()
    refute Repo.exists?(from t in Kitsulan.Threads.Thread, where: t.id == ^thread.thread_id)

    refute Repo.exists?(
             from m in Kitsulan.Messages.Message, where: m.channel_id == ^thread.thread_id
           )
  end

  test "умолчания канала: срок и медленный режим новых веток; только у текстового и новостного",
       %{conn: conn} = ctx do
    request = %G.UpdateChannelRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.public,
      default_auto_archive_minutes: 1440,
      default_thread_slowmode_ms: 10_000
    }

    assert {:ok, %{channel: channel}} =
             call(conn, @guilds, "UpdateChannel", request, token: ctx.owner)

    assert channel.default_auto_archive_minutes == 1440
    assert channel.default_thread_slowmode_ms == 10_000

    thread = create!(conn, ctx.user, ctx.public)
    assert thread.auto_archive_minutes == 1440
    assert thread.slowmode_ms == 10_000

    # Заданное при создании — сильнее умолчания.
    assert %{auto_archive_minutes: 60, slowmode_ms: 0} =
             create!(conn, ctx.user, ctx.public, auto_archive_minutes: 60, slowmode_ms: 0)

    bad = %{request | default_auto_archive_minutes: 30, default_thread_slowmode_ms: nil}

    assert {:error, "invalid_argument", _, _} =
             call(conn, @guilds, "UpdateChannel", bad, token: ctx.owner)

    voice = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_VOICE,
      name: "голос",
      default_auto_archive_minutes: 60
    }

    assert {:error, "invalid_argument", _, _} =
             call(conn, @guilds, "CreateChannel", voice, token: ctx.owner)
  end

  test "новостной ↔ текстовый: публичные ветки меняют вид; с приватными новостным не стать",
       %{conn: conn} = ctx do
    public = create!(conn, ctx.owner, ctx.public)

    to_news = %G.UpdateChannelRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.public,
      kind: :CHANNEL_KIND_NEWS
    }

    {:ok, _} = call(conn, @guilds, "UpdateChannel", to_news, token: ctx.owner)

    assert {:ok, %{thread: %{kind: :THREAD_KIND_ANNOUNCEMENT}}} =
             fetch_thread(conn, ctx.owner, public.thread_id)

    {:ok, _} =
      call(conn, @guilds, "UpdateChannel", %{to_news | kind: :CHANNEL_KIND_TEXT},
        token: ctx.owner
      )

    assert {:ok, %{thread: %{kind: :THREAD_KIND_PUBLIC}}} =
             fetch_thread(conn, ctx.owner, public.thread_id)

    create!(conn, ctx.owner, ctx.public, kind: :THREAD_KIND_PRIVATE)

    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_CHANNEL_HAS_THREADS}, _} =
             call(conn, @guilds, "UpdateChannel", to_news, token: ctx.owner)
  end
end
