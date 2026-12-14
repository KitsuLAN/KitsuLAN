defmodule KitsulanWeb.BulkMessagesTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Ecto.Query
  alias Kitsulan.{Messages, Repo}
  alias Kitsulan.Messages.Purges
  alias Kitsulan.Message.V1, as: M

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp rpc(ctx, token, method, request),
    do: call(ctx.conn, "kitsulan.message.v1.MessageService", method, request, token: token)

  defp mine(ctx, scope),
    do: rpc(ctx, ctx.user, "DeleteMyMessages", %M.DeleteMyMessagesRequest{scope: scope})

  defp clear(ctx, range, opts \\ []),
    do:
      rpc(
        ctx,
        ctx.owner,
        "ClearChannelMessages",
        struct!(%M.ClearChannelMessagesRequest{channel_id: ctx.public, range: range}, opts)
      )

  defp texts(channel),
    do:
      Repo.all(
        from m in "messages",
          where: m.channel_id == ^channel and m.kind == 0,
          order_by: m.id,
          select: m.content
      )

  defp thread(ctx) do
    {:ok, %{thread: t}} =
      call(
        ctx.conn,
        "kitsulan.thread.v1.ThreadService",
        "CreateThread",
        %Kitsulan.Thread.V1.CreateThreadRequest{channel_id: ctx.public, name: "ветка"},
        token: ctx.user
      )

    say(ctx.conn, ctx.user, t.thread_id, "в ветке")
    t.thread_id
  end

  test "снимок своего в канале включает ветки, но не чужое и не новые записи", ctx do
    t = thread(ctx)

    assert {:ok, _} =
             call(
               ctx.conn,
               "kitsulan.thread.v1.ThreadService",
               "UpdateThread",
               %Kitsulan.Thread.V1.UpdateThreadRequest{thread_id: t, archived: true},
               token: ctx.owner
             )

    say(ctx.conn, ctx.user, ctx.public, "старое")
    say(ctx.conn, ctx.owner, ctx.public, "чужое")
    assert {:ok, _} = mine(ctx, {:channel_id, ctx.public})
    say(ctx.conn, ctx.user, ctx.public, "новое")
    Purges.drain()
    assert texts(ctx.public) == ["чужое", "новое"]
    assert texts(t) == []
  end

  test "диалог и фильтр сообществ независимы от заметок, учитывают даты и исключения", ctx do
    {:ok, view} = Kitsulan.Direct.open(ctx.user_id, ctx.owner_id)
    dm = view.participant.channel_id
    for id <- [ctx.user_id, dm, ctx.public], do: say(ctx.conn, ctx.user, id, "моё")
    say(ctx.conn, ctx.owner, dm, "чужое")

    assert {:ok, _} =
             mine(
               ctx,
               {:filter,
                %M.MyMessagesFilter{
                  include_guilds: true,
                  guild_ids: [ctx.guild_id],
                  include_dms: true
                }}
             )

    Purges.drain()
    assert texts(dm) == ["чужое"]
    assert texts(ctx.user_id) == ["моё"]
    assert {:ok, _} = mine(ctx, {:filter, %M.MyMessagesFilter{include_guilds: true, end_ms: 10}})
    Purges.drain()
    assert texts(ctx.public) == ["моё"]
    assert {:ok, _} = mine(ctx, {:guild_id, ctx.guild_id})
    Purges.drain()
    assert texts(ctx.public) == []
  end

  test "выход с удалением ставит задачу только при успешном выходе", ctx do
    for token <- [ctx.owner, ctx.user], do: say(ctx.conn, token, ctx.public, "текст")

    leave = fn token ->
      call(
        ctx.conn,
        "kitsulan.guild.v1.GuildService",
        "LeaveGuild",
        %Kitsulan.Guild.V1.LeaveGuildRequest{guild_id: ctx.guild_id, delete_my_messages: true},
        token: token
      )
    end

    assert {:error, _, _, _} = leave.(ctx.owner)
    assert {:ok, %{applied: true}} = leave.(ctx.user)
    Purges.drain()
    assert texts(ctx.public) == ["текст"]
  end

  test "бывшее сообщество, без личных заметок", ctx do
    for id <- [ctx.user_id, ctx.public], do: say(ctx.conn, ctx.user, id, "моё")
    former = {:filter, %M.MyMessagesFilter{former_guilds_only: true, include_dms: true}}
    assert {:ok, _} = mine(ctx, former)
    Purges.drain()
    assert texts(ctx.public) == ["моё"]
    assert {:ok, true} = Kitsulan.Guilds.leave_guild(ctx.guild_id, ctx.user_id, 0)
    assert {:ok, _} = mine(ctx, former)
    Purges.drain()
    assert texts(ctx.public) == []
    assert texts(ctx.user_id) == ["моё"]
  end

  test "только модератор, последние N с пропуском закрепа, без вложенных веток", ctx do
    t = thread(ctx)
    say(ctx.conn, ctx.user, ctx.public, "старое")
    pinned = say(ctx.conn, ctx.user, ctx.public, "закреп").message.message_id
    say(ctx.conn, ctx.owner, ctx.public, "новое")

    assert {:ok, _} =
             rpc(ctx, ctx.owner, "PinMessage", %M.PinMessageRequest{
               channel_id: ctx.public,
               message_id: pinned
             })

    assert {:error, "permission_denied", _, _} =
             rpc(ctx, ctx.user, "ClearChannelMessages", %M.ClearChannelMessagesRequest{
               channel_id: ctx.public,
               range: {:all, true}
             })

    for range <- [nil, {:latest, 0}, {:latest, 101}, {:all, false}],
        do: assert({:error, "invalid_argument", _, _} = clear(ctx, range))

    assert {:error, _, _, _} = clear(ctx, {:all, true}, channel_id: ctx.owner_id)
    assert {:ok, %{deleted_count: 1}} = clear(ctx, {:latest, 2})
    assert texts(ctx.public) == ["старое", "закреп"]
    assert {:ok, _} = clear(ctx, {:all, true}, include_pinned: true)
    assert texts(ctx.public) == []
    assert texts(t) == ["в ветке"]
  end

  test "повтор запроса с тем же ключом не сдвигает окно последних сообщений", ctx do
    run = fn ->
      call(
        ctx.conn,
        "kitsulan.message.v1.MessageService",
        "ClearChannelMessages",
        %M.ClearChannelMessagesRequest{channel_id: ctx.public, range: {:latest, 1}},
        token: ctx.owner,
        headers: [{"idempotency-key", "f7636522-74e4-4dc9-a718-afddd26dea11"}]
      )
    end

    say(ctx.conn, ctx.user, ctx.public, "первое")
    assert {:ok, %{deleted_count: 1}} = run.()
    say(ctx.conn, ctx.user, ctx.public, "второе")
    assert {:ok, %{deleted_count: 1}} = run.()
    assert texts(ctx.public) == ["второе"]
  end

  test "явный выбор сообществ, проверка области и разбиение очереди", ctx do
    assert {:error, _, _, _} = mine(ctx, {:channel_id, ctx.secret})
    assert {:error, _, _, _} = mine(ctx, {:channel_id, ctx.user_id})

    assert {:error, "invalid_argument", _, _} =
             mine(ctx, {:filter, %M.MyMessagesFilter{start_ms: 30, end_ms: 30}})

    for i <- 1..101 do
      {:ok, _} =
        Messages.send_message(ctx.guild_id, ctx.user_id, ctx.public, %{
          content: "запись #{i}",
          nonce: 0,
          reply_to_id: nil
        })
    end

    filter = %M.MyMessagesFilter{
      include_guilds: true,
      include_only: true,
      guild_ids: [ctx.guild_id]
    }

    assert {:ok, _} = mine(ctx, {:filter, filter})
    assert Repo.aggregate("my_message_purges", :count) == 2
    Purges.drain()
    assert texts(ctx.public) == []
    assert Repo.aggregate("my_message_purges", :count) == 0
  end

  test "продолжение очистки не трогает новые сообщения", ctx do
    for i <- 1..101 do
      {:ok, _} =
        Messages.send_message(ctx.guild_id, ctx.user_id, ctx.public, %{
          content: "запись #{i}",
          nonce: 0,
          reply_to_id: nil
        })
    end

    assert {:ok, %{deleted_count: 100, next_before_id: cursor}} = clear(ctx, {:all, true})
    assert cursor > 0
    say(ctx.conn, ctx.owner, ctx.public, "новое")

    assert {:ok, %{deleted_count: 1, next_before_id: 0}} =
             clear(ctx, {:all, true}, before_id: cursor)

    assert texts(ctx.public) == ["новое"]
  end
end
