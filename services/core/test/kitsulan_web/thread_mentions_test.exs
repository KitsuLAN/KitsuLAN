defmodule KitsulanWeb.ThreadMentionsTest do
  @moduledoc """
  Ветки (Р360), шаг 3: упоминания (кто становится участником, кого зовут), уведомления ветки, поиск веток и
  сообщений в них, удаление из панели администратора.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.{Messages, Repo}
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

  defp member_ids(thread_id) do
    Repo.all(
      from m in Kitsulan.Threads.Member,
        where: m.thread_id == ^thread_id,
        order_by: m.user_id,
        select: m.user_id
    )
  end

  defp mentions(ctx, user_id, channel_id) do
    {:ok, view} = Messages.read_state(ctx.guild_id, user_id, channel_id)
    view.mention_count
  end

  defp role!(conn, ctx, user_ids) do
    create = %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "Стража"}
    {:ok, %{role: role}} = call(conn, @guilds, "CreateRole", create, token: ctx.owner)

    for user_id <- user_ids do
      update = %G.UpdateMemberRequest{
        guild_id: ctx.guild_id,
        user_id: user_id,
        replace_roles: true,
        role_ids: [role.role_id]
      }

      {:ok, _} = call(conn, @guilds, "UpdateMember", update, token: ctx.owner)
    end

    role.role_id
  end

  test "прямое упоминание: видящий канал — участник ветки и упомянут", %{conn: conn} = ctx do
    thread = create!(conn, ctx.owner, ctx.public)
    say(conn, ctx.owner, thread.thread_id, "<@#{ctx.user_id}> глянь")

    assert member_ids(thread.thread_id) == Enum.sort([ctx.owner_id, ctx.user_id])
    assert mentions(ctx, ctx.user_id, thread.thread_id) == 1
  end

  test "@everyone в ветке зовёт только участников", %{conn: conn} = ctx do
    thread = create!(conn, ctx.owner, ctx.public)
    say(conn, ctx.owner, thread.thread_id, "@everyone внимание")

    assert member_ids(thread.thread_id) == [ctx.owner_id]
    assert mentions(ctx, ctx.user_id, thread.thread_id) == 0

    {:ok, _} =
      call(conn, @threads, "JoinThread", %T.JoinThreadRequest{thread_id: thread.thread_id},
        token: ctx.user
      )

    say(conn, ctx.owner, thread.thread_id, "@everyone ещё раз")
    assert mentions(ctx, ctx.user_id, thread.thread_id) == 1
  end

  test "роль: её люди — участники публичной ветки; в приватную — нет", %{conn: conn} = ctx do
    role = role!(conn, ctx, [ctx.user_id])
    public = create!(conn, ctx.owner, ctx.public)
    %{message: message} = say(conn, ctx.owner, public.thread_id, "<@&#{role}> сбор")

    assert member_ids(public.thread_id) == Enum.sort([ctx.owner_id, ctx.user_id])
    assert mentions(ctx, ctx.user_id, public.thread_id) == 1
    refute message.thread_roles_capped

    private = create!(conn, ctx.owner, ctx.public, kind: :THREAD_KIND_PRIVATE)
    say(conn, ctx.owner, private.thread_id, "<@&#{role}> тайно")
    assert member_ids(private.thread_id) == [ctx.owner_id]
  end

  test "приватная без invitable: прямое упоминание не модератора не добавляет",
       %{conn: conn} = ctx do
    {_token, other} = invite!(conn, ctx, "badger")
    closed = create!(conn, ctx.user, ctx.public, kind: :THREAD_KIND_PRIVATE, invitable: false)
    say(conn, ctx.user, closed.thread_id, "<@#{other}> сюда")
    assert member_ids(closed.thread_id) == [ctx.user_id]

    # Модератор (владелец сообщества) — добавляет.
    {:ok, _} =
      call(
        conn,
        @threads,
        "AddThreadMember",
        %T.AddThreadMemberRequest{thread_id: closed.thread_id, user_id: ctx.owner_id},
        token: ctx.user
      )

    say(conn, ctx.owner, closed.thread_id, "<@#{other}> заходи")
    assert other in member_ids(closed.thread_id)
  end

  defp invite!(conn, ctx, username) do
    {:ok, %{invite: invite}} =
      call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    register = %Kitsulan.Identity.V1.RegisterRequest{
      username: username,
      password: "пароль-#{username}",
      instance_invite: invite.code
    }

    {:ok, user} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)
    {user.session.token, user.user.user_id}
  end

  test "уведомления ветки: участнику — свои; не участнику — нет", %{conn: conn} = ctx do
    thread = create!(conn, ctx.owner, ctx.public)

    request = %T.UpdateThreadMemberSettingsRequest{
      thread_id: thread.thread_id,
      notify: :THREAD_NOTIFY_MENTIONS,
      muted: true
    }

    assert {:error, "not_found", _, _} =
             call(conn, @threads, "UpdateThreadMemberSettings", request, token: ctx.user)

    assert {:ok, %{member: member}} =
             call(conn, @threads, "UpdateThreadMemberSettings", request, token: ctx.owner)

    assert member.notify == :THREAD_NOTIFY_MENTIONS
    assert member.muted

    {:ok, %{thread: seen}} =
      call(conn, @threads, "GetThread", %T.GetThreadRequest{thread_id: thread.thread_id},
        token: ctx.owner
      )

    assert seen.self_member.notify == :THREAD_NOTIFY_MENTIONS
    assert seen.self_member.muted
  end

  test "поиск веток: слова в имени, архив, приватные — свои; сначала с начала имени",
       %{conn: conn} = ctx do
    create!(conn, ctx.owner, ctx.public, name: "Обсуждение релиза")
    first = create!(conn, ctx.owner, ctx.public, name: "релиз 2.0")
    old = create!(conn, ctx.owner, ctx.public, name: "релиз 1.0")

    {:ok, _} =
      call(
        conn,
        @threads,
        "UpdateThread",
        %T.UpdateThreadRequest{thread_id: old.thread_id, archived: true},
        token: ctx.owner
      )

    create!(conn, ctx.owner, ctx.public, name: "релиз тайный", kind: :THREAD_KIND_PRIVATE)

    search = fn fields, token ->
      request = struct(%T.SearchThreadsRequest{channel_id: ctx.public}, fields)
      {:ok, page} = call(conn, @threads, "SearchThreads", request, token: token)
      page
    end

    page = search.([name: "релиз"], ctx.user)
    assert page.total == 3
    names = Enum.map(page.threads, & &1.name)
    assert hd(names) in ["релиз 2.0", "релиз 1.0"]
    assert List.last(names) == "Обсуждение релиза"

    assert %{total: 1, threads: [%{thread_id: id}]} = search.([name: "релиз 2"], ctx.user)
    assert id == first.thread_id

    assert %{total: 1} = search.([name: "релиз", archived: true], ctx.user)
    assert %{total: 4} = search.([name: "релиз"], ctx.owner)

    assert %{total: 3, has_more: true, threads: [_]} =
             search.([name: "релиз", limit: 1, offset: 1], ctx.user)
  end

  test "поиск сообщений находит их и в ветках — кроме чужих приватных", %{conn: conn} = ctx do
    public = create!(conn, ctx.owner, ctx.public)
    private = create!(conn, ctx.owner, ctx.public, kind: :THREAD_KIND_PRIVATE)
    say(conn, ctx.owner, public.thread_id, "кракен в публичной")
    say(conn, ctx.owner, private.thread_id, "кракен в приватной")

    {:ok, page} =
      call(
        conn,
        @messages,
        "SearchMessages",
        %M.SearchMessagesRequest{
          guild_id: ctx.guild_id,
          scope: :SEARCH_SCOPE_GUILD,
          text: "кракен"
        },
        token: ctx.user
      )

    assert Enum.map(page.messages, & &1.channel_id) == [public.thread_id]

    {:ok, page} =
      call(
        conn,
        @messages,
        "SearchMessages",
        %M.SearchMessagesRequest{
          guild_id: ctx.guild_id,
          scope: :SEARCH_SCOPE_GUILD,
          text: "кракен"
        },
        token: ctx.owner
      )

    assert Enum.sort(Enum.map(page.messages, & &1.channel_id)) ==
             Enum.sort([public.thread_id, private.thread_id])
  end

  test "панель администратора: ветки в карточке сообщества, удаление — в журнал",
       %{conn: conn} = ctx do
    thread = create!(conn, ctx.user, ctx.public, name: "на удаление")
    {:ok, card} = Kitsulan.Admin.guild(ctx.guild_id)
    assert Enum.map(card.threads, & &1.id) == [thread.thread_id]

    assert :ok =
             Kitsulan.Admin.delete_thread({:panel, ctx.owner_id}, ctx.guild_id, thread.thread_id)

    assert {:error, "not_found", _, _} =
             call(conn, @threads, "GetThread", %T.GetThreadRequest{thread_id: thread.thread_id},
               token: ctx.user
             )

    {:ok, card} = Kitsulan.Admin.guild(ctx.guild_id)
    assert card.threads == []
    assert Repo.exists?(from a in "audit_log", where: a.kind == "thread.delete")
  end
end
