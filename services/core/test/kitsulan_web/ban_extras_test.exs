defmodule KitsulanWeb.BanExtrasTest do
  @moduledoc """
  Бан на срок и удаление сообщений при бане (паритет 2.2, Р362).
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.{Ban, Expiry}
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.Purges
  alias Kitsulan.Repo
  alias Kitsulan.Thread.V1, as: T

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp ban(conn, ctx, fields) do
    request = struct(%G.BanMemberRequest{guild_id: ctx.guild_id, user_id: ctx.user_id}, fields)
    call(conn, @guilds, "BanMember", request, token: ctx.owner)
  end

  defp rejoin(conn, ctx) do
    {:ok, %{invite: invite}} =
      call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
      token: ctx.user
    )
  end

  defp history(conn, ctx, channel_id) do
    {:ok, %{messages: messages}} =
      call(conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: channel_id},
        token: ctx.owner
      )

    Enum.map(messages, & &1.content)
  end

  test "бан на срок: виден срок, вернуться нельзя; истёк — проход снимает", %{conn: conn} = ctx do
    assert {:ok, _} = ban(conn, ctx, duration_s: 3600)

    {:ok, %{bans: [listed]}} =
      call(conn, @guilds, "ListBans", %G.ListBansRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    assert_in_delta listed.expires_at_ms, System.os_time(:millisecond) + 3_600_000, 5_000
    assert {:error, "permission_denied", _, _} = rejoin(conn, ctx)

    # Срок вышел: в базе — раньше сейчас; процесс сообщества узнаёт об этом от прохода.
    Repo.update_all(Ban, set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)])
    assert Expiry.sweep() == 1
    refute Repo.exists?(Ban)
    assert {:ok, _} = rejoin(conn, ctx)
  end

  test "пределы: срок от минуты до двух лет, удаление — до 7 дней", %{conn: conn} = ctx do
    assert {:error, "invalid_argument", _, _} = ban(conn, ctx, duration_s: 30)
    assert {:error, "invalid_argument", _, _} = ban(conn, ctx, duration_s: 3 * 365 * 24 * 3600)
    assert {:error, "invalid_argument", _, _} = ban(conn, ctx, delete_message_s: 8 * 24 * 3600)
    refute Repo.exists?(Ban)
  end

  test "удаление при бане: сообщения за окно в каналах и ветках, старше окна — остаются",
       %{conn: conn} = ctx do
    say(conn, ctx.user, ctx.public, "давнее")
    say(conn, ctx.owner, ctx.public, "владельца")
    Process.sleep(1_500)

    {:ok, %{thread: thread}} =
      call(
        conn,
        "kitsulan.thread.v1.ThreadService",
        "CreateThread",
        %T.CreateThreadRequest{channel_id: ctx.public, name: "ветка"},
        token: ctx.user
      )

    for n <- 1..3, do: say(conn, ctx.user, ctx.public, "свежее #{n}")
    say(conn, ctx.user, thread.thread_id, "в ветке")

    assert {:ok, _} = ban(conn, ctx, delete_message_s: 1)
    assert Repo.aggregate(from(p in "message_purges"), :count) == 1

    # Четыре сообщения и системные заметки ветки от его имени — как у Fluxer, всё, что он написал.
    assert Purges.drain() >= 4
    assert Repo.aggregate(from(p in "message_purges"), :count) == 0

    assert Enum.sort(history(conn, ctx, ctx.public)) == ["владельца", "давнее"]
    refute "в ветке" in history(conn, ctx, thread.thread_id)
    assert Purges.drain() == 0
  end
end
