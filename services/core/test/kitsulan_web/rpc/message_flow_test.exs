defmodule KitsulanWeb.Rpc.MessageFlowTest do
  use KitsulanWeb.ConnCase, async: false

  import Bitwise
  import Ecto.Query
  import KitsulanWeb.RpcHelpers

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.Change
  alias Kitsulan.Repo
  alias Kitsulan.Snowflake

  @messages "kitsulan.message.v1.MessageService"

  setup :put_client_ip

  setup do
    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(Guilds.Supervisor) do
        DynamicSupervisor.terminate_child(Guilds.Supervisor, pid)
      end
    end)
  end

  # Владелец, гильдия с #общий и голосовым, одно сообщение до вступления
  # второго пользователя, второй пользователь — по инвайту.
  setup %{conn: conn} do
    setup_request = %Inst.SetupInstanceRequest{
      setup_code: SetupCode.issue(),
      instance_name: "Нора",
      admin_username: "owner",
      admin_password: "пароль-владельца"
    }

    {:ok, setup} =
      call(conn, "kitsulan.instance.v1.InstanceService", "SetupInstance", setup_request)

    owner = setup.session.token

    create = %G.CreateGuildRequest{
      name: "Нора",
      initial_channels: [
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "общий"},
        %G.InitialChannel{kind: :CHANNEL_KIND_VOICE, name: "Голос"}
      ]
    }

    {:ok, %{guild: guild}} =
      call(conn, "kitsulan.guild.v1.GuildService", "CreateGuild", create, token: owner)

    :ok = quiet_joins(conn, guild.guild_id, owner)
    {:ok, state} = Guilds.state(guild.guild_id)
    channels = Map.new(state.channels, fn {id, c} -> {c.name, id} end)
    ctx = %{guild_id: guild.guild_id, channel_id: channels["общий"], voice_id: channels["Голос"]}

    {:ok, _} = send_message(conn, ctx, owner, "до вступления")

    invite = %G.CreateInviteRequest{guild_id: guild.guild_id}

    {:ok, %{invite: invite}} =
      call(conn, "kitsulan.guild.v1.GuildService", "CreateInvite", invite, token: owner)

    register = %Id.RegisterRequest{
      username: "fox",
      password: "пароль-лисы",
      instance_invite: invite.code
    }

    {:ok, user} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)

    {:ok,
     Map.merge(ctx, %{
       owner: owner,
       owner_id: setup.admin.user_id,
       user: user.session.token,
       user_id: user.user.user_id
     })}
  end

  defp send_message(conn, ctx, token, content, opts \\ []) do
    request = %M.SendMessageRequest{
      channel_id: Keyword.get(opts, :channel_id, ctx.channel_id),
      content: content,
      nonce: Keyword.get(opts, :nonce, 0)
    }

    call(conn, @messages, "SendMessage", request,
      token: token,
      headers: Keyword.get(opts, :headers, [])
    )
  end

  defp history(conn, ctx, token, anchor \\ nil, limit \\ 0) do
    request = %M.GetHistoryRequest{
      channel_id: ctx.channel_id,
      anchor: anchor,
      limit: limit
    }

    call(conn, @messages, "GetHistory", request, token: token)
  end

  defp changes(conn, ctx, token, since) do
    request = %M.GetChannelChangesRequest{
      channel_id: ctx.channel_id,
      since_pts: since
    }

    call(conn, @messages, "GetChannelChanges", request, token: token)
  end

  defp read_state(conn, ctx, token, message_id \\ 0) do
    request = %M.AckReadRequest{
      channel_id: ctx.channel_id,
      message_id: message_id
    }

    {:ok, %{read_state: state}} = call(conn, @messages, "AckRead", request, token: token)
    state
  end

  test "история несёт людей рядом с сообщениями (Р20)", %{conn: conn} = ctx do
    {:ok, _} = send_message(conn, ctx, ctx.owner, "второе")

    {:ok, page} = history(conn, ctx, ctx.user)

    assert Enum.map(page.messages, & &1.content) == ["до вступления", "второе"]
    assert [%{username: "owner"}] = page.users
    assert [%{user_id: owner_id}] = page.members
    assert owner_id == ctx.owner_id
    assert page.state.pts == 2
    refute page.has_older
  end

  test "повтор с Idempotency-Key не плодит сообщений; nonce видит только автор",
       %{conn: conn} = ctx do
    key = [nonce: 777, headers: [{"idempotency-key", "send-0123456789abcdef"}]]
    {:ok, first} = send_message(conn, ctx, ctx.owner, "один раз", key)
    {:ok, again} = send_message(conn, ctx, ctx.owner, "один раз", key)

    assert again.message.message_id == first.message.message_id
    assert again.pts == first.pts

    {:ok, owner_page} = history(conn, ctx, ctx.owner)
    {:ok, user_page} = history(conn, ctx, ctx.user)

    assert length(owner_page.messages) == 2
    assert List.last(owner_page.messages).nonce == 777
    assert List.last(user_page.messages).nonce == 0

    # Тот же nonce без ключа — новое сообщение: nonce только эхо, повторы ловит не он (Ш5.3г).
    {:ok, other} = send_message(conn, ctx, ctx.owner, "ещё раз", nonce: 777)
    assert other.message.message_id != first.message.message_id
  end

  # nonce — fixed64, клиент берёт его из всего диапазона; в базе — знаковый bigint.
  test "nonce от 2^63 сохраняется и возвращается как был", %{conn: conn} = ctx do
    for nonce <- [1 <<< 63, (1 <<< 64) - 1] do
      {:ok, first} = send_message(conn, ctx, ctx.owner, "большой nonce", nonce: nonce)
      assert first.message.nonce == nonce

      {:ok, page} = history(conn, ctx, ctx.owner)
      assert List.last(page.messages).nonce == nonce
    end
  end

  test "идентификатор больше 2^63−1 — нарушение поля, а не 500", %{conn: conn} = ctx do
    request = %M.GetHistoryRequest{channel_id: 1 <<< 63}

    assert {:error, "invalid_argument", detail, _conn} =
             call(conn, @messages, "GetHistory", request, token: ctx.owner)

    assert [%{field: "channel_id"}] = detail.field_violations
  end

  test "канал знает своего владельца (Р90): несуществующий — не найден", %{conn: conn} = ctx do
    request = %M.GetHistoryRequest{channel_id: 12_345}

    assert {:error, "not_found", _, _} =
             call(conn, @messages, "GetHistory", request, token: ctx.owner)
  end

  test "правка, удаление и новое, пока клиент был офлайн, доходят догонкой",
       %{conn: conn} = ctx do
    {:ok, a} = send_message(conn, ctx, ctx.owner, "старое")
    {:ok, b} = send_message(conn, ctx, ctx.owner, "лишнее")
    {:ok, cached} = history(conn, ctx, ctx.user)
    since = cached.state.pts

    edit = %M.EditMessageRequest{
      channel_id: ctx.channel_id,
      message_id: a.message.message_id,
      content: "исправленное"
    }

    {:ok, %{applied: true}} = call(conn, @messages, "EditMessage", edit, token: ctx.owner)

    delete = %M.DeleteMessagesRequest{
      channel_id: ctx.channel_id,
      message_ids: [b.message.message_id]
    }

    {:ok, %{pts: deleted_pts}} = call(conn, @messages, "DeleteMessages", delete, token: ctx.owner)
    {:ok, c} = send_message(conn, ctx, ctx.owner, "новое")

    {:ok, %{result: {:changes, got}}} = changes(conn, ctx, ctx.user, since)

    assert [
             %{kind: {:upserted, %{content: "исправленное", edited_at_ms: edited}}},
             %{kind: {:deleted, %{message_ids: [deleted_id]}}, pts: ^deleted_pts},
             %{kind: {:upserted, %{content: "новое"}}}
           ] = got.changes

    assert edited > 0
    assert deleted_id == b.message.message_id
    assert got.pts == c.pts
    refute got.has_more

    # Уже догнал — пусто.
    {:ok, %{result: {:changes, empty}}} = changes(conn, ctx, ctx.user, got.pts)
    assert empty.changes == []
  end

  test "журнал уже не помнит пропущенного — ChannelTooLong", %{conn: conn} = ctx do
    for n <- 1..3, do: {:ok, _} = send_message(conn, ctx, ctx.owner, "#{n}")

    # Изменения старше срока журнала: уборка стирает их и сдвигает горизонт
    # в голове потока.
    long_ago = DateTime.add(DateTime.utc_now(), -31 * 86_400, :second)

    Kitsulan.DataCase.as_owner(fn ->
      Repo.update_all(from(c in Change, where: c.channel_id == ^ctx.channel_id and c.pts < 4),
        set: [inserted_at: long_ago]
      )
    end)

    assert %{changes: 3} = Kitsulan.Janitor.sweep()
    assert Repo.get(Kitsulan.Messages.ChannelState, ctx.channel_id).horizon_pts == 3

    {:ok, %{result: {:too_long, too_long}}} = changes(conn, ctx, ctx.user, 0)

    assert Enum.map(too_long.messages, & &1.content) == ["до вступления", "1", "2", "3"]
    assert too_long.pts == 4
  end

  # Голова потока помнит id из «будущего» — процесс канала на узле, чей генератор отстал (другой
  # узел, часы без батарейки): id выдаёт запасной генератор базы, дальше узел снова сам (Р313).
  test "id сообщений канала не идут назад и при отставших часах", %{conn: conn} = ctx do
    {:ok, first} = send_message(conn, ctx, ctx.owner, "раньше")
    ahead = Snowflake.compose(Snowflake.parse(first.message.message_id).unix_ms + 200, 5, 7)

    Kitsulan.DataCase.as_owner(fn ->
      Repo.update_all(
        from(s in Kitsulan.Messages.ChannelState, where: s.channel_id == ^ctx.channel_id),
        set: [last_issued_id: ahead]
      )
    end)

    {:ok, second} = send_message(conn, ctx, ctx.owner, "позже")

    assert Snowflake.parse(second.message.message_id) == %{
             Snowflake.parse(ahead)
             | node: 1023,
               seq: 0
           }

    {:ok, third} = send_message(conn, ctx, ctx.owner, "ещё позже")
    assert third.message.message_id > second.message.message_id
    assert Snowflake.parse(third.message.message_id).node != 1023

    {:ok, page} = history(conn, ctx, ctx.owner)

    assert Enum.map(Enum.take(page.messages, -3), & &1.content) ==
             ["раньше", "позже", "ещё позже"]
  end

  # Р313: генератор узла впереди часов (догнал id базы, часы ушли назад) кладёт id подряд в одну
  # миллисекунду; вступление — рубеж генератора, а не часы.
  test "генератор впереди часов — сообщения до вступления прочитаны", %{conn: conn} = ctx do
    Snowflake.advance_past(Snowflake.compose(System.os_time(:millisecond) + 200, 0, 0))
    {:ok, _} = send_message(conn, ctx, ctx.owner, "впереди часов")

    {:ok, %{invite: invite}} =
      call(
        conn,
        "kitsulan.guild.v1.GuildService",
        "CreateInvite",
        %G.CreateInviteRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    register = %Id.RegisterRequest{
      username: "wolf",
      password: "пароль-волка",
      instance_invite: invite.code
    }

    {:ok, wolf} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)
    assert %{unread_count: 0} = read_state(conn, ctx, wolf.session.token)

    {:ok, _} = send_message(conn, ctx, ctx.owner, "после вступления")
    assert %{unread_count: 1} = read_state(conn, ctx, wolf.session.token)
  end

  test "выход из сообщества уносит прочитанное", %{conn: conn} = ctx do
    {:ok, sent} = send_message(conn, ctx, ctx.owner, "прочитай")
    read_state(conn, ctx, ctx.user, sent.message.message_id)

    rows = fn ->
      Repo.aggregate(
        from(r in Kitsulan.Messages.ReadState, where: r.user_id == ^ctx.user_id),
        :count
      )
    end

    assert rows.() == 1

    leave = %G.LeaveGuildRequest{guild_id: ctx.guild_id}
    {:ok, _} = call(conn, "kitsulan.guild.v1.GuildService", "LeaveGuild", leave, token: ctx.user)
    assert rows.() == 0
  end

  test "без упоминаний, реакций и вложений строк нет, сообщение читается с пустыми списками",
       %{conn: conn} = ctx do
    {:ok, sent} = send_message(conn, ctx, ctx.owner, "без упоминаний")
    id = sent.message.message_id

    %{rows: [[rows, participants]]} =
      Repo.query!(
        """
        SELECT (SELECT count(*) FROM message_user_mentions WHERE message_id = $1) +
               (SELECT count(*) FROM message_role_mentions WHERE message_id = $1) +
               (SELECT count(*) FROM message_reaction_counts WHERE message_id = $1) +
               (SELECT count(*) FROM message_attachments WHERE message_id = $1),
               call_participant_ids
        FROM messages WHERE id = $1
        """,
        [id]
      )

    assert {rows, participants} == {0, []}

    assert %{rows: [[[], [], [], [], []]]} =
             Repo.query!(
               """
               SELECT mention_user_ids, mention_role_ids, reaction_emojis, reaction_counts, attachments
               FROM message_views WHERE id = $1
               """,
               [id]
             )

    assert sent.message.mention_user_ids == []
  end

  test "отстал больше своего предела (Р105) — сразу последние сообщения", %{conn: conn} = ctx do
    for n <- 1..3, do: {:ok, _} = send_message(conn, ctx, ctx.owner, "#{n}")

    lagging = fn max_lag ->
      request = %M.GetChannelChangesRequest{
        channel_id: ctx.channel_id,
        since_pts: 0,
        max_lag: max_lag
      }

      {:ok, %{result: result}} =
        call(conn, @messages, "GetChannelChanges", request, token: ctx.user)

      result
    end

    # Голова — pts 4, отставание 4: предел 2 — ChannelTooLong, 10 — обычная догонка.
    assert {:too_long, %{pts: 4}} = lagging.(2)
    assert {:changes, %{pts: 4}} = lagging.(10)
  end

  test "непрочитанное считает сервер; до вступления — не непрочитанное", %{conn: conn} = ctx do
    assert %{unread_count: 0, mention_count: 0} = read_state(conn, ctx, ctx.user)

    {:ok, _} = send_message(conn, ctx, ctx.owner, "просто так")
    {:ok, last} = send_message(conn, ctx, ctx.owner, "эй <@#{ctx.user_id}>, глянь")

    assert %{unread_count: 2, mention_count: 1} = read_state(conn, ctx, ctx.user)

    assert %{unread_count: 0, mention_count: 0} =
             read_state(conn, ctx, ctx.user, last.message.message_id)

    # Своё сообщение — сразу прочитанное.
    assert %{unread_count: 0} = read_state(conn, ctx, ctx.owner)
  end

  test "@everyone без права — просто текст", %{conn: conn} = ctx do
    {:ok, sent} = send_message(conn, ctx, ctx.user, "@everyone привет")
    refute sent.message.mention_everyone

    assert %{mention_count: 0} = read_state(conn, ctx, ctx.owner)
  end

  test "права на правку и удаление", %{conn: conn} = ctx do
    {:ok, owners} = send_message(conn, ctx, ctx.owner, "владельца")
    {:ok, users} = send_message(conn, ctx, ctx.user, "лисы")

    edit = %M.EditMessageRequest{
      channel_id: ctx.channel_id,
      message_id: owners.message.message_id,
      content: "взлом"
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, @messages, "EditMessage", edit, token: ctx.user)

    delete_owners = %M.DeleteMessagesRequest{
      channel_id: ctx.channel_id,
      message_ids: [owners.message.message_id]
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, @messages, "DeleteMessages", delete_owners, token: ctx.user)

    delete_users = %{delete_owners | message_ids: [users.message.message_id]}

    assert {:ok, %{pts: pts}} =
             call(conn, @messages, "DeleteMessages", delete_users, token: ctx.owner)

    assert pts > 0

    # Повтор по уже удалённому — успех без изменения.
    assert {:ok, %{pts: 0}} =
             call(conn, @messages, "DeleteMessages", delete_users, token: ctx.owner)
  end

  test "офлайн-правка старше применённой не применяется (Р23)", %{conn: conn} = ctx do
    {:ok, sent} = send_message(conn, ctx, ctx.owner, "черновик")

    edit = fn content, at ->
      request = %M.EditMessageRequest{
        channel_id: ctx.channel_id,
        message_id: sent.message.message_id,
        content: content,
        issued_at_ms: at
      }

      call(conn, @messages, "EditMessage", request, token: ctx.owner)
    end

    now = System.os_time(:millisecond)
    assert {:ok, %{applied: true}} = edit.("с ноутбука", now)

    assert {:ok, %{applied: false, message: %{content: "с ноутбука"}}} =
             edit.("с телефона", now - 60_000)

    # Убежавшие на час часы не перебивают правку, сделанную позже: будущее —
    # это время сервера.
    assert {:ok, %{applied: true}} = edit.("из будущего", now + 3_600_000)
    assert {:ok, %{applied: true, message: %{content: "сейчас"}}} = edit.("сейчас", 0)
  end

  test "страницы истории: до, после, вокруг", %{conn: conn} = ctx do
    sent = for n <- 1..10, do: elem(send_message(conn, ctx, ctx.owner, "#{n}"), 1).message
    fifth = Enum.at(sent, 4).message_id

    {:ok, around} = history(conn, ctx, ctx.user, {:around_id, fifth}, 4)
    assert Enum.map(around.messages, & &1.content) == ["3", "4", "5", "6"]
    assert around.has_older and around.has_newer

    {:ok, before} = history(conn, ctx, ctx.user, {:before_id, fifth}, 2)
    assert Enum.map(before.messages, & &1.content) == ["3", "4"]
    assert before.has_older and before.has_newer

    {:ok, after_} = history(conn, ctx, ctx.user, {:after_id, fifth}, 100)
    assert Enum.map(after_.messages, & &1.content) == ~w(6 7 8 9 10)
    refute after_.has_newer
  end

  test "история нескольких каналов: отказ по каналу — в его записи, люди — один раз",
       %{conn: conn} = ctx do
    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_TEXT,
      name: "второй"
    }

    {:ok, %{channel: second}} =
      call(conn, "kitsulan.guild.v1.GuildService", "CreateChannel", create, token: ctx.owner)

    {:ok, _} = send_message(conn, ctx, ctx.owner, "во втором", channel_id: second.channel_id)
    {:ok, %{message: last}} = send_message(conn, ctx, ctx.owner, "последнее")

    request = %M.GetHistoriesRequest{
      requests: [
        %M.GetHistoryRequest{channel_id: second.channel_id},
        %M.GetHistoryRequest{channel_id: 12_345},
        %M.GetHistoryRequest{channel_id: ctx.channel_id, anchor: {:around_id, last.message_id}}
      ]
    }

    {:ok, response} = call(conn, @messages, "GetHistories", request, token: ctx.user)

    assert [
             %{channel_id: first_id, result: {:page, first}},
             %{channel_id: 12_345, result: {:error, %{code: :ERROR_CODE_NOT_FOUND}}},
             %{channel_id: general_id, result: {:page, general}}
           ] = response.channels

    assert first_id == second.channel_id
    assert general_id == ctx.channel_id
    assert Enum.map(first.messages, & &1.content) == ["во втором"]
    assert Enum.map(general.messages, & &1.content) == ["до вступления", "последнее"]
    assert general.state.channel_id == ctx.channel_id and general.state.pts == 2
    assert [%{username: "owner"}] = response.users
    assert [%{user_id: owner_id}] = response.members
    assert owner_id == ctx.owner_id
  end

  # Р311 шаг 5: пачка читает страницы всех каналов одним запросом — окна те же, что у истории канала.
  test "окна пачки историй — как у истории канала при любом якоре", %{conn: conn} = ctx do
    sent =
      for n <- 1..10, do: elem(send_message(conn, ctx, ctx.owner, "#{n}"), 1).message.message_id

    middle = Enum.at(sent, 4)

    for anchor <- [nil, {:before_id, middle}, {:after_id, middle}, {:around_id, middle}],
        limit <- [3, 4, 50] do
      single = %M.GetHistoryRequest{channel_id: ctx.channel_id, anchor: anchor, limit: limit}
      {:ok, one} = call(conn, @messages, "GetHistory", single, token: ctx.user)

      {:ok, %{channels: [%{result: {:page, batch}}]}} =
        call(conn, @messages, "GetHistories", %M.GetHistoriesRequest{requests: [single]},
          token: ctx.user
        )

      assert {Enum.map(batch.messages, & &1.message_id), batch.has_older, batch.has_newer} ==
               {Enum.map(one.messages, & &1.message_id), one.has_older, one.has_newer},
             "#{inspect(anchor)}, #{limit}"
    end
  end

  test "пачка историй проверяется целиком", %{conn: conn} = ctx do
    histories = fn requests ->
      call(conn, @messages, "GetHistories", %M.GetHistoriesRequest{requests: requests},
        token: ctx.user
      )
    end

    assert {:ok, %{channels: []}} = histories.([])

    twice = List.duplicate(%M.GetHistoryRequest{channel_id: ctx.channel_id}, 2)
    assert {:error, "invalid_argument", _, _} = histories.(twice)

    # `limit` 0 — 50 по умолчанию: шесть окон — 300 сообщений.
    six = for id <- 1..6, do: %M.GetHistoryRequest{channel_id: id}
    assert {:error, "invalid_argument", _, _} = histories.(six)

    many = for id <- 1..26, do: %M.GetHistoryRequest{channel_id: id, limit: 1}
    assert {:error, "invalid_argument", _, _} = histories.(many)
  end

  test "в чат голосового канала пишут, как в текстовый: история и поиск (Р353)",
       %{conn: conn} = ctx do
    {:ok, %{message: sent}} =
      send_message(conn, ctx, ctx.owner, "алло, слышно?", channel_id: ctx.voice_id)

    {:ok, page} =
      call(conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: ctx.voice_id},
        token: ctx.user
      )

    assert [%M.Message{message_id: id, content: "алло, слышно?"}] = page.messages
    assert id == sent.message_id

    {:ok, found} =
      call(
        conn,
        @messages,
        "SearchMessages",
        %M.SearchMessagesRequest{
          guild_id: ctx.guild_id,
          scope: :SEARCH_SCOPE_GUILD,
          text: "слышно"
        },
        token: ctx.user
      )

    assert Enum.map(found.messages, & &1.message_id) == [sent.message_id]
  end

  test "уборка удаляет журнал старше срока инстанса", ctx do
    old = DateTime.add(DateTime.utc_now(), -31 * 86_400, :second)

    Kitsulan.DataCase.as_owner(fn ->
      Repo.insert!(%Change{
        channel_id: ctx.channel_id,
        pts: 1_000,
        op: :upsert,
        message_ids: [1],
        inserted_at: old
      })
    end)

    assert %{changes: removed} = Kitsulan.Janitor.sweep()
    assert removed >= 1
    refute Repo.exists?(from c in Change, where: c.pts == 1_000)
  end
end
