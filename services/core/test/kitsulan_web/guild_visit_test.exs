defmodule KitsulanWeb.GuildVisitTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Guilds.{Invite, Visit}
  alias Kitsulan.{Guilds, Repo}

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"
  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup ctx do
    {:ok, _} =
      call(ctx.conn, @guilds, "LeaveGuild", %G.LeaveGuildRequest{guild_id: ctx.guild_id},
        token: ctx.user
      )

    {:ok, %{invite: invite}} =
      call(
        ctx.conn,
        @guilds,
        "CreateInvite",
        %G.CreateInviteRequest{guild_id: ctx.guild_id, channel_id: ctx.secret, max_uses: 1},
        token: ctx.owner
      )

    {:ok, code: invite.code}
  end

  defp enable(ctx, value),
    do:
      call(
        ctx.conn,
        @guilds,
        "UpdateGuild",
        %G.UpdateGuildRequest{guild_id: ctx.guild_id, visits_enabled: value},
        token: ctx.owner
      )

  defp link(ctx, value),
    do:
      call(
        ctx.conn,
        @guilds,
        "SetInviteVisit",
        %G.SetInviteVisitRequest{guild_id: ctx.guild_id, code: ctx.code, allow_visit: value},
        token: ctx.owner
      )

  defp start(ctx),
    do:
      call(ctx.conn, @guilds, "StartVisit", %G.StartVisitRequest{code: ctx.code}, token: ctx.user)

  defp join(ctx),
    do:
      call(ctx.conn, @guilds, "JoinVisit", %G.JoinVisitRequest{guild_id: ctx.guild_id},
        token: ctx.user
      )

  defp history(ctx, channel),
    do:
      call(
        ctx.conn,
        @messages,
        "GetHistory",
        %M.GetHistoryRequest{channel_id: channel, visiting: true},
        token: ctx.user
      )

  defp open(ctx) do
    assert {:ok, _} = enable(ctx, true)
    assert {:ok, _} = link(ctx, true)
    assert {:ok, %{member: false} = r} = start(ctx)
    assert r.channel_id == ctx.public
    r
  end

  test "оба разрешения нужны, визит не тратит инвайт и не создаёт участия", ctx do
    assert {:error, "permission_denied", _, _} = start(ctx)
    assert {:ok, _} = enable(ctx, true)
    assert {:error, "permission_denied", _, _} = start(ctx)
    assert {:error, "permission_denied", _, _} = link(%{ctx | owner: ctx.user}, true)
    r = open(ctx)
    assert {:ok, ^r} = start(ctx)
    assert Repo.get!(Invite, ctx.code).uses == 0
    refute ctx.guild_id in Guilds.member_guild_ids(ctx.user_id)
    assert {:error, _, _, _} = history(ctx, ctx.secret)

    assert {:error, _, _, _} =
             call(
               ctx.conn,
               @messages,
               "SendMessage",
               %M.SendMessageRequest{channel_id: ctx.public, content: "нет"},
               token: ctx.user
             )

    assert {:ok, _} = join(ctx)
    assert Repo.get!(Invite, ctx.code).uses == 1
    assert ctx.guild_id in Guilds.member_guild_ids(ctx.user_id)
    refute Repo.get(Visit, ctx.user_id)
  end

  test "видны только разрешённый канал и его текст, события прерываются при отзыве", ctx do
    say(ctx.conn, ctx.owner, ctx.public, "история")
    say(ctx.conn, ctx.owner, ctx.secret, "секрет")
    {client, _, _} = sync(ctx.port, ctx.user)
    open(ctx)
    {client, %{kind: {:opened, %{snapshot: s}}}} = next_ephemeral(client, :visit_event)
    assert s.guild.visiting and is_nil(s.self_member)
    assert Enum.map(s.channels, & &1.channel_id) == [ctx.public]

    assert {:ok, %{messages: [%{content: "история"}], members: [], state: nil}} =
             history(ctx, ctx.public)

    say(ctx.conn, ctx.owner, ctx.secret, "скрыто")
    say(ctx.conn, ctx.owner, ctx.public, "видно")

    {client, %{kind: {:message_created, %{message: %{content: "видно"}}}}} =
      next_ephemeral(client, :visit_event)

    assert {:ok, _} = link(ctx, false)
    assert {_, %{kind: {:ended, _}}} = next_ephemeral(client, :visit_event)
    assert {:error, _, _, _} = history(ctx, ctx.public)
    assert {:error, _, _, _} = join(ctx)
  end

  test "после перезагрузки видимые каналы визита уже в Synced, отдельно от членств", ctx do
    open(ctx)
    {client, synced, _} = sync(ctx.port, ctx.user)
    refute Enum.any?(synced.guilds, &(&1.guild_id == ctx.guild_id))
    assert synced.visit.guild.guild_id == ctx.guild_id
    assert synced.visit.guild.visiting and is_nil(synced.visit.self_member)
    assert Enum.map(synced.visit.channels, & &1.channel_id) == [ctx.public]
    assert {:ok, _} = link(ctx, false)
    assert {_, %{kind: {:ended, _}}} = next_ephemeral(client, :visit_event)
    {_, after_revoke, _} = sync(ctx.port, ctx.user)
    assert is_nil(after_revoke.visit)
  end

  test "выход, отключение, срок, пауза и удаление ссылки закрывают визит", ctx do
    open(ctx)

    assert {:ok, _} =
             call(ctx.conn, @guilds, "EndVisit", %G.EndVisitRequest{guild_id: ctx.guild_id},
               token: ctx.user
             )

    refute Visit.current(ctx.user_id)
    open(ctx)
    assert {:ok, _} = enable(ctx, false)
    refute Visit.current(ctx.user_id)
    open(ctx)
    Repo.update_all(Visit, set: [started_at: DateTime.add(DateTime.utc_now(), -86401, :second)])
    assert {:error, _, _, _} = history(ctx, ctx.public)
    assert {:error, _, _, _} = join(ctx)
    open(ctx)
    assert {:ok, _} = Guilds.update_guild(ctx.guild_id, ctx.owner_id, %{invites_paused: true})
    refute Visit.current(ctx.user_id)
    assert {:ok, _} = Guilds.update_guild(ctx.guild_id, ctx.owner_id, %{invites_paused: false})
    open(ctx)
    assert {:ok, _} = Guilds.revoke_invite(ctx.owner_id, ctx.code)
    refute Visit.current(ctx.user_id)
  end

  test "семидневная граница действует и при запросе вокруг старого сообщения", ctx do
    say(ctx.conn, ctx.owner, ctx.public, "старое")

    %{rows: [[id]]} =
      Kitsulan.DataCase.as_owner(fn ->
        Repo.query!(
          "UPDATE messages SET inserted_at = now() - interval '8 days' WHERE channel_id=$1 RETURNING id",
          [ctx.public]
        )
      end)

    say(ctx.conn, ctx.owner, ctx.public, "новое")
    open(ctx)
    assert {:ok, %{messages: [%{content: "новое"}], has_older: false}} = history(ctx, ctx.public)
    req = %M.GetHistoryRequest{channel_id: ctx.public, visiting: true, anchor: {:around_id, id}}

    assert {:ok, %{messages: [%{content: "новое"}]}} =
             call(ctx.conn, @messages, "GetHistory", req, token: ctx.user)
  end

  test "визит в другое сообщество заменяет первый, бан закрывает просмотр", ctx do
    open(ctx)

    {:ok, %{guild: g}} =
      call(ctx.conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Другое"},
        token: ctx.owner
      )

    {:ok, %{invite: i}} =
      call(ctx.conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: g.guild_id},
        token: ctx.owner
      )

    other = %{ctx | guild_id: g.guild_id, code: i.code}
    {:ok, _} = enable(other, true)
    {:ok, _} = link(other, true)
    assert {:ok, _} = start(other)
    assert {:error, _, _, _} = history(ctx, ctx.public)
    assert {:error, _, _, _} = join(ctx)
    assert {:ok, _} = Guilds.ban_member(g.guild_id, ctx.owner_id, ctx.user_id, "")
    refute Visit.current(ctx.user_id)
    assert {:error, _, _, _} = start(other)
  end
end
