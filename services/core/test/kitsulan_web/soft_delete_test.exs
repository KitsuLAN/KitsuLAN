defmodule KitsulanWeb.SoftDeleteTest do
  # Мягкое удаление и уборка порциями — вариант А `docs/REVIEW_db.md` (§ 2.1, § 7.3).
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.RpcHelpers

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.{Guilds, Janitor, Repo}
  alias Kitsulan.Guilds.{Channel, Guild, Member}
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.{Message, ReadState}

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"

  setup :put_client_ip

  setup do
    on_exit(fn ->
      for {_, pid, _, _} <- DynamicSupervisor.which_children(Guilds.Supervisor) do
        DynamicSupervisor.terminate_child(Guilds.Supervisor, pid)
      end
    end)
  end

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
        %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: "флуд"}
      ]
    }

    {:ok, %{guild: guild}} = call(conn, @guilds, "CreateGuild", create, token: owner)
    {:ok, state} = Guilds.state(guild.guild_id)
    channels = Map.new(state.channels, fn {id, c} -> {c.name, id} end)

    {:ok,
     %{
       owner: owner,
       owner_id: setup.admin.user_id,
       guild_id: guild.guild_id,
       general: channels["общий"],
       flood: channels["флуд"]
     }}
  end

  defp say(conn, ctx, channel_id, content) do
    request = %M.SendMessageRequest{
      guild_id: ctx.guild_id,
      channel_id: channel_id,
      content: content
    }

    {:ok, sent} = call(conn, @messages, "SendMessage", request, token: ctx.owner)
    sent.message
  end

  defp messages_in(channel_id),
    do: Repo.aggregate(from(m in Message, where: m.channel_id == ^channel_id), :count)

  test "guild_id сообщения — из запроса: в строке его больше нет", %{conn: conn} = ctx do
    message = say(conn, ctx, ctx.general, "привет")
    assert message.guild_id == ctx.guild_id
  end

  test "удалённый канал сразу недоступен, сообщения стирает уборка", %{conn: conn} = ctx do
    say(conn, ctx, ctx.flood, "раз")
    say(conn, ctx, ctx.flood, "два")
    say(conn, ctx, ctx.general, "остаюсь")

    delete = %G.DeleteChannelRequest{guild_id: ctx.guild_id, channel_id: ctx.flood}
    {:ok, _} = call(conn, @guilds, "DeleteChannel", delete, token: ctx.owner)

    history = %M.GetHistoryRequest{guild_id: ctx.guild_id, channel_id: ctx.flood}

    assert {:error, "not_found", _, _} =
             call(conn, @messages, "GetHistory", history, token: ctx.owner)

    # Строки на месте до уборки; после перезапуска процесса канала всё равно нет.
    assert messages_in(ctx.flood) == 2
    {:ok, state} = Guilds.state(ctx.guild_id)
    refute Map.has_key?(state.channels, ctx.flood)

    assert %{deleted_messages: 2, deleted_channels: 1, deleted_guilds: 0} =
             Janitor.purge_deleted()

    assert messages_in(ctx.flood) == 0
    assert messages_in(ctx.general) == 1
    refute Repo.get(Channel, ctx.flood)
  end

  test "удалённое сообщество: вне списков сразу, строки — после уборки", %{conn: conn} = ctx do
    say(conn, ctx, ctx.general, "последнее слово")

    delete = %G.DeleteGuildRequest{guild_id: ctx.guild_id}
    {:ok, _} = call(conn, @guilds, "DeleteGuild", delete, token: ctx.owner)

    assert Guilds.member_guild_ids(ctx.owner_id) == []
    assert Repo.aggregate(Member.of_user(ctx.owner_id), :count) == 0

    history = %M.GetHistoryRequest{guild_id: ctx.guild_id, channel_id: ctx.general}

    assert {:error, "not_found", _, _} =
             call(conn, @messages, "GetHistory", history, token: ctx.owner)

    assert %Guild{deleted_at: %DateTime{}} = Repo.get(Guild, ctx.guild_id)

    assert %{deleted_messages: 1, deleted_channels: 2, deleted_guilds: 1} =
             Janitor.purge_deleted()

    refute Repo.get(Guild, ctx.guild_id)
    assert Repo.aggregate(from(m in Member, where: m.guild_id == ^ctx.guild_id), :count) == 0
    assert Repo.aggregate(from(r in ReadState, where: r.channel_id == ^ctx.general), :count) == 0
  end

  test "уборка стирает сообщения порциями, пока не сотрёт все", ctx do
    now = DateTime.utc_now()

    # Порция — 5000: на одну больше, чтобы понадобилась вторая.
    rows =
      for n <- 1..5_001 do
        %{
          id: Kitsulan.Snowflake.next_id(),
          channel_id: ctx.flood,
          content: "сообщение #{n}",
          created_pts: n,
          inserted_at: now
        }
      end

    rows |> Enum.chunk_every(2_000) |> Enum.each(&Repo.insert_all(Message, &1))
    assert messages_in(ctx.flood) == 5_001

    Repo.update_all(from(c in Channel, where: c.id == ^ctx.flood),
      set: [deleted_at: DateTime.utc_now()]
    )

    assert %{deleted_messages: 5_001, deleted_channels: 1} = Janitor.purge_deleted()
    assert messages_in(ctx.flood) == 0
  end

  test "уборка: истёкшие больше 30 дней назад приглашения и отозванные устройства", ctx do
    long_ago = DateTime.add(DateTime.utc_now(), -31 * 86_400, :second)
    recently = DateTime.add(DateTime.utc_now(), -86_400, :second)

    for {code, expires_at} <- [{"old", long_ago}, {"fresh", recently}] do
      Repo.insert!(%Kitsulan.Guilds.Invite{
        code: code,
        guild_id: ctx.guild_id,
        inviter_id: ctx.owner_id,
        expires_at: expires_at
      })
    end

    for {name, revoked_at} <- [{"старое", long_ago}, {"недавнее", recently}] do
      Repo.insert!(%Kitsulan.Identity.Device{
        id: Kitsulan.Snowflake.next_id(),
        user_id: ctx.owner_id,
        name: name,
        token_hash: :crypto.strong_rand_bytes(32),
        last_seen_at: revoked_at,
        revoked_at: revoked_at
      })
    end

    for {n, used_at} <- [{1, long_ago}, {2, recently}, {3, nil}] do
      Repo.insert!(%Kitsulan.Identity.RecoveryCode{
        user_id: ctx.owner_id,
        code_hash: <<n>>,
        used_at: used_at
      })
    end

    assert %{guild_invites: 1, revoked_devices: 1, used_recovery_codes: 1} = Janitor.sweep()

    assert Repo.get(Kitsulan.Guilds.Invite, "fresh")
    refute Repo.get(Kitsulan.Guilds.Invite, "old")

    names =
      Repo.all(
        from d in Kitsulan.Identity.Device,
          where: d.user_id == ^ctx.owner_id and not is_nil(d.revoked_at),
          select: d.name
      )

    assert names == ["недавнее"]
  end
end
