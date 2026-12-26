defmodule KitsulanWeb.GuildVisitTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Gateway.V1, as: GW
  alias KitsulanWeb.GatewayClient, as: Client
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

  test "публикация в каталоге не заменяет разрешения на визит и не открывает историю", ctx do
    alias Kitsulan.Home.V1, as: H
    service = "kitsulan.home.v1.HomeService"

    assert {:ok, _} =
             call(
               ctx.conn,
               service,
               "SubmitDirectory",
               %H.SubmitDirectoryRequest{
                 guild_id: ctx.guild_id,
                 details: %H.DirectoryDetails{
                   category: "gaming",
                   language: "ru",
                   description: "Вечерние игры"
                 }
               },
               token: ctx.owner
             )

    assert {:ok, %{cards: [pending]}} =
             call(
               ctx.conn,
               service,
               "ListDirectory",
               %H.ListDirectoryRequest{view: :DIRECTORY_VIEW_PENDING},
               token: ctx.owner
             )

    assert {:ok, _} =
             call(
               ctx.conn,
               service,
               "ReviewDirectory",
               %H.ReviewDirectoryRequest{
                 guild_id: ctx.guild_id,
                 version: pending.version,
                 decision: :DIRECTORY_STATUS_APPROVED
               },
               token: ctx.owner
             )

    id = ctx.guild_id

    assert {:ok, %{cards: [%{guild_id: ^id, member: false, joinable: true}]}} =
             call(
               ctx.conn,
               service,
               "ListDirectory",
               %H.ListDirectoryRequest{view: :DIRECTORY_VIEW_PUBLIC},
               token: ctx.user
             )

    assert {:error, _, _, _} = start(ctx)
    assert {:ok, _} = enable(ctx, true)
    assert {:error, _, _, _} = start(ctx)
    assert {:error, _, _, _} = history(ctx, ctx.public)
    assert {:error, _, _, _} = join(ctx)
    assert {:ok, _} = link(ctx, true)
    assert {:ok, %{member: false}} = start(ctx)
    assert {:ok, _} = history(ctx, ctx.public)
    assert {:error, _, _, _} = history(ctx, ctx.secret)
  end

  test "порог включает первую миллисекунду до вступления и не открывает визит", ctx do
    old = say(ctx.conn, ctx.owner, ctx.public, "граница раньше").message.message_id
    Process.sleep(5)
    id = say(ctx.conn, ctx.owner, ctx.public, "граница сейчас").message.message_id
    open(ctx)

    update = fn ms ->
      call(
        ctx.conn,
        @guilds,
        "UpdateGuild",
        %G.UpdateGuildRequest{guild_id: ctx.guild_id, message_history_cutoff_ms: ms},
        token: ctx.owner
      )
    end

    assert {:ok, _} = update.(Kitsulan.Snowflake.parse(id).unix_ms)

    deny = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.public,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        deny: Kitsulan.Guilds.Permissions.mask([:read_history])
      }
    }

    assert {:ok, _} = call(ctx.conn, @guilds, "SetPermissionOverwrite", deny, token: ctx.owner)
    assert {:error, _, _, _} = history(ctx, ctx.public)
    assert {:ok, _} = join(ctx)

    read = fn token ->
      call(ctx.conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: ctx.public},
        token: token
      )
    end

    reply = %M.SendMessageRequest{channel_id: ctx.public, content: "цитата", reply_to_id: old}

    assert {:error, "not_found", _, _} =
             call(ctx.conn, @messages, "SendMessage", reply, token: ctx.user)

    assert {:ok, %{message: %{message_id: reply_id, reply_to: %M.ReplyPreview{}}}} =
             call(ctx.conn, @messages, "SendMessage", reply, token: ctx.owner)

    assert {:ok, %{messages: visible}} = read.(ctx.user)
    assert %{reply_to: nil} = Enum.find(visible, &(&1.message_id == reply_id))

    assert {:ok, %{result: {:changes, changes}}} =
             call(
               ctx.conn,
               @messages,
               "GetChannelChanges",
               %M.GetChannelChangesRequest{channel_id: ctx.public},
               token: ctx.user
             )

    updates = for %{kind: {:upserted, m}} <- changes.changes, do: m
    refute Enum.any?(updates, &(&1.message_id == old))
    assert %{reply_to: nil} = Enum.find(updates, &(&1.message_id == reply_id))
    assert Enum.any?(visible, &(&1.message_id == id))
    refute Enum.any?(visible, &(&1.message_id == old))
    batch = %M.GetHistoriesRequest{requests: [%M.GetHistoryRequest{channel_id: ctx.public}]}

    assert {:ok, %{channels: [%{result: {:page, page}}]}} =
             call(ctx.conn, @messages, "GetHistories", batch, token: ctx.user)

    assert page.messages == visible
    search = %M.SearchMessagesRequest{channel_ids: [ctx.public], text: "граница"}

    assert {:ok, %{messages: [%{message_id: ^id}]}} =
             call(ctx.conn, @messages, "SearchMessages", search, token: ctx.user)

    assert {:ok, %{messages: all}} = read.(ctx.owner)
    assert Enum.any?(all, &(&1.message_id == old))
    assert {:ok, _} = update.(0)
    assert {:error, "permission_denied", _, _} = read.(ctx.user)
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

    {client,
     %{kind: {:message_created, %{message: %{content: "видно", visit_inserted_at_ms: at}}}}} =
      next_ephemeral(client, :visit_event)

    assert at > 0

    assert {:ok, %{messages: [_, %{content: "видно", visit_inserted_at_ms: ^at}]}} =
             history(ctx, ctx.public)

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

  test "визит не даёт прав участника на историю, поиск, изменения и закрепления", ctx do
    id = say(ctx.conn, ctx.owner, ctx.public, "доступно").message.message_id
    open(ctx)
    assert {:ok, %{messages: [_]}} = history(ctx, ctx.public)

    for {method, request} <- [
          {"GetHistory", %M.GetHistoryRequest{channel_id: ctx.public}},
          {"GetAttachmentTicket", %M.GetAttachmentTicketRequest{channel_id: ctx.public}},
          {"GetAttachmentSwarmPass", %M.GetAttachmentSwarmPassRequest{channel_id: ctx.public}},
          {"GetMessageRevisions",
           %M.GetMessageRevisionsRequest{channel_id: ctx.public, message_id: id}},
          {"GetPinnedMessages", %M.GetPinnedMessagesRequest{channel_id: ctx.public}},
          {"GetChannelChanges", %M.GetChannelChangesRequest{channel_id: ctx.public}},
          {"SearchMessages",
           %M.SearchMessagesRequest{channel_ids: [ctx.public], text: "доступно"}}
        ] do
      assert {:error, code, _, _} = call(ctx.conn, @messages, method, request, token: ctx.user)
      assert code in ["permission_denied", "not_found", "invalid_argument"]
    end

    batch = %M.GetHistoriesRequest{
      requests: [%M.GetHistoryRequest{visiting: true, channel_id: ctx.public}]
    }

    assert {:ok, %{channels: [%{result: {:error, _}}], users: [], members: []}} =
             call(ctx.conn, @messages, "GetHistories", batch, token: ctx.user)
  end

  test "отзыв любого права @everyone убирает канал из действующего визита и нового снимка", ctx do
    request = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_TEXT,
      name: "проверка"
    }

    assert {:ok, %{channel: %{channel_id: id}}} =
             call(ctx.conn, @guilds, "CreateChannel", request, token: ctx.owner)

    say(ctx.conn, ctx.owner, id, "до")
    open(ctx)

    for permission <- [:read_history, :view_channel] do
      {offline, ready, _} = sync(ctx.port, ctx.user)
      Client.close(offline)
      {client, synced, _} = sync(ctx.port, ctx.user)
      assert Enum.any?(synced.visit.channels, &(&1.channel_id == id))
      assert {:ok, %{messages: [_ | _]}} = history(ctx, id)

      deny = %G.SetPermissionOverwriteRequest{
        guild_id: ctx.guild_id,
        channel_id: id,
        overwrite: %G.PermissionOverwrite{
          target: :OVERWRITE_TARGET_ROLE,
          target_id: ctx.guild_id,
          deny: Kitsulan.Guilds.Permissions.mask([permission])
        }
      }

      assert {:ok, _} = call(ctx.conn, @guilds, "SetPermissionOverwrite", deny, token: ctx.owner)
      {client, %{kind: {:opened, %{snapshot: s}}}} = next_ephemeral(client, :visit_event)
      assert Enum.map(s.channels, & &1.channel_id) == [ctx.public]
      assert {:error, "permission_denied", _, _} = history(ctx, id)
      resumed = Client.connect(ctx.port)
      {resumed, %GW.ServerFrame{kind: {:hello, _}}} = Client.recv(resumed)
      resume = %GW.Resume{token: ctx.user, session_id: ready.session_id, last_seq: 0}
      resumed = send_kind(resumed, :resume, resume)
      {resumed, %GW.ServerFrame{kind: {:resumed, _}}} = Client.recv(resumed)
      {resumed, %{kind: {:opened, %{snapshot: current}}}} = next_ephemeral(resumed, :visit_event)
      assert Enum.map(current.channels, & &1.channel_id) == [ctx.public]
      Client.close(resumed)
      {_, fresh, _} = sync(ctx.port, ctx.user)
      assert Enum.map(fresh.visit.channels, & &1.channel_id) == [ctx.public]
      say(ctx.conn, ctx.owner, id, "во время запрета")
      say(ctx.conn, ctx.owner, ctx.public, "контроль")

      {client, %{kind: {:message_created, %{message: %{content: "контроль"}}}}} =
        next_ephemeral(client, :visit_event)

      restore = %G.DeletePermissionOverwriteRequest{
        guild_id: ctx.guild_id,
        channel_id: id,
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id
      }

      assert {:ok, _} =
               call(ctx.conn, @guilds, "DeletePermissionOverwrite", restore, token: ctx.owner)

      {_, %{kind: {:opened, %{snapshot: restored}}}} = next_ephemeral(client, :visit_event)
      assert Enum.any?(restored.channels, &(&1.channel_id == id))
      assert {:ok, %{messages: rows}} = history(ctx, id)
      assert List.last(rows).content == "во время запрета"
    end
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

    # Не раскрываем даже ID старого сообщения через событие удаления.
    channel = ctx.public

    refute Kitsulan.Messages.visit_event(
             ctx.guild_id,
             ctx.user_id,
             channel,
             :message_updated,
             id
           )

    assert {:ok,
            %{
              messages: [%{content: "новое", message_id: fresh, visit_inserted_at_ms: at}],
              has_older: false
            }} = history(ctx, ctx.public)

    assert at > 0
    req = %M.GetHistoryRequest{channel_id: ctx.public, visiting: true, anchor: {:around_id, id}}

    assert {:ok, %{messages: [%{content: "новое"}]}} =
             call(ctx.conn, @messages, "GetHistory", req, token: ctx.user)

    {client, _, _} = sync(ctx.port, ctx.user)
    delete = %M.DeleteMessagesRequest{channel_id: channel, message_ids: [id, fresh]}
    assert {:ok, _} = call(ctx.conn, @messages, "DeleteMessages", delete, token: ctx.owner)

    assert {_, %{kind: {:messages_deleted, %{message_ids: [^fresh]}}}} =
             next_ephemeral(client, :visit_event)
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
