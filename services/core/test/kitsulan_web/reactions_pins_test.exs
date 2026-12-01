defmodule KitsulanWeb.ReactionsPinsTest do
  @moduledoc "Ш4в: реакции и закрепы (Р59, Р75) — в гильдиях и личных каналах."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.Reaction
  alias Kitsulan.Relationship.V1, as: R
  alias Kitsulan.Repo
  alias KitsulanWeb.GatewayClient, as: Client

  @messages "kitsulan.message.v1.MessageService"

  # Двадцать разных эмодзи и двадцать первый.
  @twenty ~w(👍 👎 😀 😂 😍 😢 😡 🎉 🔥 💯 🙏 👀 🤔 🦊 🐺 🍕 ☕ 🚀 ✅ ❌)
  @extra "🌚"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # --- Команды ---

  defp react(conn, token, channel_id, message_id, emoji) do
    request = %M.AddReactionRequest{
      channel_id: channel_id,
      message_id: message_id,
      emoji: emoji
    }

    call(conn, @messages, "AddReaction", request, token: token)
  end

  defp unreact(conn, token, channel_id, message_id, emoji) do
    request = %M.RemoveReactionRequest{
      channel_id: channel_id,
      message_id: message_id,
      emoji: emoji
    }

    call(conn, @messages, "RemoveReaction", request, token: token)
  end

  # Чужая реакция (Р294): `user_id` — чью снять.
  defp unreact_of(conn, token, channel_id, message_id, emoji, user_id) do
    request = %M.RemoveReactionRequest{
      channel_id: channel_id,
      message_id: message_id,
      emoji: emoji,
      user_id: user_id
    }

    call(conn, @messages, "RemoveReaction", request, token: token)
  end

  defp clear(conn, token, channel_id, message_id, emoji) do
    request = %M.ClearReactionsRequest{
      channel_id: channel_id,
      message_id: message_id,
      emoji: emoji
    }

    call(conn, @messages, "ClearReactions", request, token: token)
  end

  defp reactors(conn, token, channel_id, message_id, emoji, after_id \\ 0, limit \\ 0) do
    request = %M.GetReactionUsersRequest{
      channel_id: channel_id,
      message_id: message_id,
      emoji: emoji,
      after_user_id: after_id,
      limit: limit
    }

    with {:ok, page} <- call(conn, @messages, "GetReactionUsers", request, token: token),
         do: {:ok, Enum.map(page.users, & &1.user_id), page.has_more}
  end

  defp pin(conn, token, channel_id, message_id) do
    request = %M.PinMessageRequest{
      channel_id: channel_id,
      message_id: message_id
    }

    call(conn, @messages, "PinMessage", request, token: token)
  end

  defp unpin(conn, token, channel_id, message_id) do
    request = %M.UnpinMessageRequest{
      channel_id: channel_id,
      message_id: message_id
    }

    call(conn, @messages, "UnpinMessage", request, token: token)
  end

  defp pinned(conn, token, channel_id) do
    request = %M.GetPinnedMessagesRequest{channel_id: channel_id}
    call(conn, @messages, "GetPinnedMessages", request, token: token)
  end

  defp history(conn, token, channel_id) do
    request = %M.GetHistoryRequest{channel_id: channel_id}
    {:ok, page} = call(conn, @messages, "GetHistory", request, token: token)
    page
  end

  defp changes(conn, token, channel_id, since) do
    request = %M.GetChannelChangesRequest{
      channel_id: channel_id,
      since_pts: since
    }

    {:ok, %{result: {:changes, got}}} =
      call(conn, @messages, "GetChannelChanges", request, token: token)

    got
  end

  defp overwrite(conn, ctx, allow, deny) do
    request = %G.SetPermissionOverwriteRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.public,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: ctx.guild_id,
        allow: Permissions.mask(allow),
        deny: Permissions.mask(deny)
      }
    }

    {:ok, _} =
      call(conn, "kitsulan.guild.v1.GuildService", "SetPermissionOverwrite", request,
        token: ctx.owner
      )
  end

  # Событие вида `kind` — `{клиент, seq, событие}`.
  defp event(client, kind, timeout \\ 2_000) do
    case Client.recv_until(
           client,
           &match?(%GW.ServerFrame{kind: {:event, %{kind: {^kind, _}}}}, &1),
           timeout
         ) do
      {client, %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {^kind, e}}}}} -> {client, seq, e}
      {client, :timeout} -> {client, nil, :timeout}
    end
  end

  defp summary(%M.Message{reactions: reactions}),
    do: Enum.map(reactions, &{&1.emoji, &1.count, &1.me})

  # --- Гильдия ---

  test "поставить и снять: повтор безвреден, событие всем с pts, сводка в истории глазами каждого",
       %{conn: conn, port: port} = ctx do
    {owner_client, _ready, _} = sync(port, ctx.owner)
    sent = say(conn, ctx.owner, ctx.public, "голосуем")
    id = sent.message.message_id

    # @everyone новой гильдии ставит реакции сразу (Р36, Р75).
    {:ok, %{pts: pts1}} = react(conn, ctx.user, ctx.public, id, "👍")
    assert pts1 == sent.pts + 1

    {owner_client, seq, got} = event(owner_client, :reaction_updated)
    assert seq > 0

    assert %GW.ReactionUpdated{
             guild_id: guild_id,
             channel_id: channel_id,
             message_id: ^id,
             emoji: "👍",
             added: true,
             count: 1,
             pts: ^pts1
           } = got

    assert {guild_id, channel_id, got.user_id} == {ctx.guild_id, ctx.public, ctx.user_id}

    # Повтор — успех без изменения и без события.
    {:ok, %{pts: 0}} = react(conn, ctx.user, ctx.public, id, "👍")

    {:ok, %{pts: pts2}} = react(conn, ctx.owner, ctx.public, id, "👍")
    {:ok, %{pts: pts3}} = react(conn, ctx.user, ctx.public, id, "❤️")
    assert {pts2, pts3} == {pts1 + 1, pts1 + 2}

    {owner_client, _, %{count: 2, pts: ^pts2}} = event(owner_client, :reaction_updated)
    {owner_client, _, %{emoji: "❤️", count: 1}} = event(owner_client, :reaction_updated)

    [message] =
      Enum.filter(
        history(conn, ctx.user, ctx.public).messages,
        &(&1.message_id == id)
      )

    assert summary(message) == [{"👍", 2, true}, {"❤️", 1, true}]

    [message] =
      Enum.filter(
        history(conn, ctx.owner, ctx.public).messages,
        &(&1.message_id == id)
      )

    assert summary(message) == [{"👍", 2, true}, {"❤️", 1, false}]

    # Снять: число падает, с последней реакцией эмодзи уходит из сводки.
    {:ok, %{pts: pts4}} = unreact(conn, ctx.user, ctx.public, id, "❤️")
    {_owner_client, _, removed} = event(owner_client, :reaction_updated)
    assert %{emoji: "❤️", added: false, count: 0, pts: ^pts4} = removed
    {:ok, %{pts: 0}} = unreact(conn, ctx.user, ctx.public, id, "❤️")

    # Вернувшийся эмодзи встаёт в конец.
    {:ok, _} = unreact(conn, ctx.user, ctx.public, id, "👍")
    {:ok, _} = react(conn, ctx.user, ctx.public, id, "🔥")
    {:ok, _} = unreact(conn, ctx.owner, ctx.public, id, "👍")
    {:ok, _} = react(conn, ctx.owner, ctx.public, id, "👍")

    [message] =
      Enum.filter(
        history(conn, ctx.user, ctx.public).messages,
        &(&1.message_id == id)
      )

    assert summary(message) == [{"🔥", 1, true}, {"👍", 1, false}]
  end

  test "реакция — только Unicode-эмодзи", %{conn: conn} = ctx do
    id = say(conn, ctx.owner, ctx.public, "тест").message.message_id

    for bad <- ["", "a", "👍👍", ":smile:", "<:fox:123>", "1", "👍 "] do
      assert {:error, "invalid_argument", %{field_violations: [%{field: "emoji"}]}, _} =
               react(conn, ctx.user, ctx.public, id, bad)
    end

    for good <- ["👍🏽", "👨‍👩‍👧‍👦", "🇷🇺", "#️⃣", "🏴󠁧󠁢󠁥󠁮󠁧󠁿", "❤️", "❤"] do
      assert {:ok, %{pts: pts}} = react(conn, ctx.user, ctx.public, id, good)
      assert pts > 0
    end
  end

  test "права: ADD_REACTIONS и PIN_MESSAGES; снять свою можно без права; чужой канал не виден",
       %{conn: conn} = ctx do
    id = say(conn, ctx.owner, ctx.public, "правила").message.message_id
    {:ok, _} = react(conn, ctx.user, ctx.public, id, "👍")

    # Закреплять @everyone по умолчанию не может; владелец — может.
    assert {:error, "permission_denied", _, _} = pin(conn, ctx.user, ctx.public, id)
    assert {:ok, %{pts: pts}} = pin(conn, ctx.owner, ctx.public, id)
    assert pts > 0

    overwrite(conn, ctx, [:pin_messages], [:add_reactions])

    assert {:error, "permission_denied", _, _} =
             react(conn, ctx.user, ctx.public, id, "🔥")

    assert {:ok, %{pts: removed}} = unreact(conn, ctx.user, ctx.public, id, "👍")
    assert removed > 0
    assert {:ok, %{pts: unpinned}} = unpin(conn, ctx.user, ctx.public, id)
    assert unpinned > 0

    # Без чтения истории — ни реакций, ни закрепов, ни списка.
    overwrite(conn, ctx, [:pin_messages], [:read_history])

    assert {:error, "permission_denied", _, _} =
             react(conn, ctx.user, ctx.public, id, "🔥")

    assert {:error, "permission_denied", _, _} = pin(conn, ctx.user, ctx.public, id)
    assert {:error, "permission_denied", _, _} = pinned(conn, ctx.user, ctx.public)

    # Сообщение чужого канала по id своего канала не находится.
    secret = say(conn, ctx.owner, ctx.secret, "тайна").message.message_id

    assert {:error, "not_found", _, _} =
             react(conn, ctx.owner, ctx.public, secret, "👍")
  end

  test "пределы: 21-й разный эмодзи и 51-й закреп — LIMIT_EXCEEDED", %{conn: conn} = ctx do
    id = say(conn, ctx.owner, ctx.public, "много").message.message_id

    for emoji <- @twenty,
        do: {:ok, _} = react(conn, ctx.owner, ctx.public, id, emoji)

    assert {:error, "failed_precondition", %{code: :ERROR_CODE_LIMIT_EXCEEDED}, _} =
             react(conn, ctx.owner, ctx.public, id, @extra)

    # К уже стоящим присоединиться можно, повтор — тоже.
    assert {:ok, %{pts: pts}} = react(conn, ctx.user, ctx.public, id, "🦊")
    assert pts > 0
    assert {:ok, %{pts: 0}} = react(conn, ctx.owner, ctx.public, id, "🦊")

    # Освободилось место — новый эмодзи встаёт.
    {:ok, _} = unreact(conn, ctx.owner, ctx.public, id, "👍")
    assert {:ok, _} = react(conn, ctx.owner, ctx.public, id, @extra)

    ids =
      for n <- 1..51, do: say(conn, ctx.owner, ctx.public, "№#{n}").message.message_id

    {first_50, [last]} = Enum.split(ids, 50)
    for m <- first_50, do: {:ok, %{pts: _}} = pin(conn, ctx.owner, ctx.public, m)

    assert {:error, "failed_precondition", %{code: :ERROR_CODE_LIMIT_EXCEEDED}, _} =
             pin(conn, ctx.owner, ctx.public, last)

    # Повтор закрепа при полном списке — успех без изменения.
    assert {:ok, %{pts: 0}} = pin(conn, ctx.owner, ctx.public, hd(first_50))

    {:ok, _} = unpin(conn, ctx.owner, ctx.public, hd(first_50))
    assert {:ok, %{pts: p}} = pin(conn, ctx.owner, ctx.public, last)
    assert p > 0
  end

  test "закреплённые: список по времени закрепа, событие с pts, удаление снимает закреп и реакции",
       %{conn: conn, port: port} = ctx do
    {fox, _ready, _} = sync(port, ctx.user)
    a = say(conn, ctx.owner, ctx.public, "первое").message
    b = say(conn, ctx.user, ctx.public, "второе").message

    {:ok, %{pts: pts}} = pin(conn, ctx.owner, ctx.public, b.message_id)
    {fox, seq, got} = event(fox, :pin_updated)
    assert seq > 0
    assert %GW.PinUpdated{message_id: message_id, pts: ^pts, pinned_at_ms: at} = got
    assert {message_id, got.user_id, got.guild_id} == {b.message_id, ctx.owner_id, ctx.guild_id}
    assert at > 0

    {:ok, %{pts: a_pts}} = pin(conn, ctx.owner, ctx.public, a.message_id)
    {fox, _, %GW.PinUpdated{pts: ^a_pts}} = event(fox, :pin_updated)
    {:ok, _} = react(conn, ctx.user, ctx.public, a.message_id, "📌")

    {:ok, list} = pinned(conn, ctx.user, ctx.public)
    assert Enum.map(list.messages, & &1.message_id) == [a.message_id, b.message_id]
    assert [{"📌", 1, true}] = summary(hd(list.messages))
    assert Enum.all?(list.messages, &(&1.pinned_at_ms > 0))

    # Люди рядом с сообщениями (Р20), состояние канала — для событий после ответа.
    assert Enum.sort(Enum.map(list.users, & &1.user_id)) == Enum.sort([ctx.owner_id, ctx.user_id])
    assert list.state.pts > 0

    # История тоже показывает закреп.
    [hb] =
      Enum.filter(
        history(conn, ctx.user, ctx.public).messages,
        &(&1.message_id == b.message_id)
      )

    assert hb.pinned_at_ms == at

    # Открепить: событие с нулём, повтор — успех без изменения.
    {:ok, %{pts: unpinned}} = unpin(conn, ctx.owner, ctx.public, b.message_id)
    {_fox, _, %GW.PinUpdated{pinned_at_ms: 0, pts: ^unpinned}} = event(fox, :pin_updated)
    {:ok, %{pts: 0}} = unpin(conn, ctx.owner, ctx.public, b.message_id)

    # Удаление уносит закреп и реакции.
    delete = %M.DeleteMessagesRequest{
      channel_id: ctx.public,
      message_ids: [a.message_id]
    }

    {:ok, _} = call(conn, @messages, "DeleteMessages", delete, token: ctx.owner)
    {:ok, %{messages: []}} = pinned(conn, ctx.user, ctx.public)
    assert Repo.aggregate(from(r in Reaction, where: r.message_id == ^a.message_id), :count) == 0
  end

  test "догонка по pts: реакции и закреп — сообщением целиком, одним на порцию",
       %{conn: conn} = ctx do
    sent = say(conn, ctx.owner, ctx.public, "популярное")
    id = sent.message.message_id
    other = say(conn, ctx.owner, ctx.public, "соседнее")

    {:ok, _} = react(conn, ctx.user, ctx.public, id, "👍")
    {:ok, _} = react(conn, ctx.owner, ctx.public, id, "👍")
    {:ok, _} = react(conn, ctx.owner, ctx.public, id, "🎉")
    {:ok, %{pts: last}} = pin(conn, ctx.owner, ctx.public, id)

    # С момента до создания: создание и четыре изменения — одно сообщение,
    # на месте создания и уже со сводкой; соседнее — после него, по порядку.
    got = changes(conn, ctx.user, ctx.public, sent.pts - 1)
    assert got.pts == last
    refute got.has_more

    assert [
             %{kind: {:upserted, m}, pts: created_pts},
             %{kind: {:upserted, %{content: "соседнее"}}, pts: other_pts}
           ] =
             got.changes

    assert {created_pts, other_pts} == {sent.pts, other.pts}
    assert m.message_id == id
    assert summary(m) == [{"👍", 2, true}, {"🎉", 1, false}]
    assert m.pinned_at_ms > 0

    # Глазами владельца «сам» — другой.
    owner_view = changes(conn, ctx.owner, ctx.public, other.pts)
    assert [%{kind: {:upserted, owner_m}}] = owner_view.changes
    assert summary(owner_m) == [{"👍", 2, true}, {"🎉", 1, true}]

    # Снятая реакция и откреп тоже доходят догонкой.
    {:ok, _} = unreact(conn, ctx.owner, ctx.public, id, "🎉")
    {:ok, %{pts: unpinned}} = unpin(conn, ctx.owner, ctx.public, id)
    got = changes(conn, ctx.user, ctx.public, last)
    assert [%{kind: {:upserted, m}}] = got.changes
    assert got.pts == unpinned
    assert summary(m) == [{"👍", 2, true}]
    assert m.pinned_at_ms == 0
  end

  test "правка несёт сводку реакций глазами каждого получателя",
       %{conn: conn, port: port} = ctx do
    {owner_client, _, _} = sync(port, ctx.owner)
    {fox, _, _} = sync(port, ctx.user)
    id = say(conn, ctx.owner, ctx.public, "черновик").message.message_id
    {:ok, _} = react(conn, ctx.user, ctx.public, id, "👍")

    edit = %M.EditMessageRequest{
      channel_id: ctx.public,
      message_id: id,
      content: "чистовик"
    }

    {:ok, %{message: own}} = call(conn, @messages, "EditMessage", edit, token: ctx.owner)
    assert summary(own) == [{"👍", 1, false}]

    {_, _, %{message: for_owner}} = event(owner_client, :message_updated)
    {_, _, %{message: for_fox}} = event(fox, :message_updated)
    assert summary(for_owner) == [{"👍", 1, false}]
    assert summary(for_fox) == [{"👍", 1, true}]
  end

  # --- Личный канал ---

  describe "кто поставил и чужие реакции (Р294)" do
    test "кто поставил: по возрастанию id страницами — тем, кто читает канал",
         %{conn: conn} = ctx do
      id = say(conn, ctx.owner, ctx.public, "кто за?").message.message_id
      {:ok, _} = react(conn, ctx.user, ctx.public, id, "👍")
      {:ok, _} = react(conn, ctx.owner, ctx.public, id, "👍")
      {:ok, _} = react(conn, ctx.user, ctx.public, id, "🔥")
      [first, second] = Enum.sort([ctx.owner_id, ctx.user_id])

      assert {:ok, [^first, ^second], false} = reactors(conn, ctx.user, ctx.public, id, "👍")
      assert {:ok, [^first], true} = reactors(conn, ctx.user, ctx.public, id, "👍", 0, 1)
      assert {:ok, [^second], false} = reactors(conn, ctx.user, ctx.public, id, "👍", first, 1)
      assert {:ok, [], false} = reactors(conn, ctx.user, ctx.public, id, "🌚")

      assert {:error, "invalid_argument", _, _} = reactors(conn, ctx.user, ctx.public, id, "a")

      # Без чтения истории — не видно и кто поставил.
      overwrite(conn, ctx, [], [:read_history])

      assert {:error, "permission_denied", _, _} =
               reactors(conn, ctx.user, ctx.public, id, "👍")
    end

    test "чужую и все разом — с manage_messages; события с pts; повтор безвреден",
         %{conn: conn, port: port} = ctx do
      {fox, _, _} = sync(port, ctx.user)
      id = say(conn, ctx.owner, ctx.public, "голосуем").message.message_id
      {:ok, _} = react(conn, ctx.user, ctx.public, id, "👍")
      {:ok, _} = react(conn, ctx.user, ctx.public, id, "❤️")
      {:ok, _} = react(conn, ctx.owner, ctx.public, id, "👍")
      {:ok, _} = react(conn, ctx.owner, ctx.public, id, "🔥")

      for _ <- 1..4, do: {_, _, _} = event(fox, :reaction_updated)

      # Без права — ни чужой, ни всех.
      assert {:error, "permission_denied", _, _} =
               unreact_of(conn, ctx.user, ctx.public, id, "👍", ctx.owner_id)

      assert {:error, "permission_denied", _, _} = clear(conn, ctx.user, ctx.public, id, "")
      assert {:error, "permission_denied", _, _} = clear(conn, ctx.user, ctx.public, id, "👍")

      # Своя по своему id — как без него.
      assert {:ok, %{pts: own}} = unreact_of(conn, ctx.user, ctx.public, id, "❤️", ctx.user_id)
      {fox, _, %{emoji: "❤️", count: 0, pts: ^own}} = event(fox, :reaction_updated)

      # Владелец снимает реакцию Лисы: в событии — чья она.
      assert {:ok, %{pts: one}} = unreact_of(conn, ctx.owner, ctx.public, id, "👍", ctx.user_id)
      {fox, _, removed} = event(fox, :reaction_updated)
      assert %{user_id: user_id, emoji: "👍", added: false, count: 1, pts: ^one} = removed
      assert user_id == ctx.user_id
      assert {:ok, %{pts: 0}} = unreact_of(conn, ctx.owner, ctx.public, id, "👍", ctx.user_id)

      # Все одним эмодзи.
      assert {:ok, %{pts: emoji_pts}} = clear(conn, ctx.owner, ctx.public, id, "👍")
      {fox, seq, cleared} = event(fox, :reactions_cleared)
      assert seq > 0

      assert %GW.ReactionsCleared{message_id: ^id, emoji: "👍", pts: ^emoji_pts} = cleared
      assert {cleared.guild_id, cleared.channel_id} == {ctx.guild_id, ctx.public}
      assert {:ok, %{pts: 0}} = clear(conn, ctx.owner, ctx.public, id, "👍")

      [message] =
        Enum.filter(history(conn, ctx.user, ctx.public).messages, &(&1.message_id == id))

      assert summary(message) == [{"🔥", 1, false}]

      # Все разом.
      {:ok, _} = react(conn, ctx.user, ctx.public, id, "🎉")
      {fox, _, _} = event(fox, :reaction_updated)
      assert {:ok, %{pts: all_pts}} = clear(conn, ctx.owner, ctx.public, id, "")
      {_fox, _, %GW.ReactionsCleared{emoji: "", pts: ^all_pts}} = event(fox, :reactions_cleared)
      assert {:ok, %{pts: 0}} = clear(conn, ctx.owner, ctx.public, id, "")

      [message] =
        Enum.filter(history(conn, ctx.user, ctx.public).messages, &(&1.message_id == id))

      assert summary(message) == []

      assert Repo.aggregate(from(r in Reaction, where: r.message_id == ^id), :count) == 0

      # Догонка — сообщением целиком.
      got = changes(conn, ctx.user, ctx.public, emoji_pts)
      assert [%{kind: {:upserted, %{message_id: ^id, reactions: []}}}] = got.changes
      assert got.pts == all_pts
    end

    test "личный канал: чужие не снимаются, свою по своему id — можно", %{conn: conn} = ctx do
      {:ok, %{channel: %{channel_id: dm}}} =
        call(
          conn,
          "kitsulan.direct.v1.DirectService",
          "OpenDirectChannel",
          %D.OpenDirectChannelRequest{user_id: ctx.user_id},
          token: ctx.owner
        )

      send = %M.SendMessageRequest{channel_id: dm, content: "привет", nonce: 8}
      {:ok, sent} = call(conn, @messages, "SendMessage", send, token: ctx.owner)
      id = sent.message.message_id
      {:ok, _} = react(conn, ctx.user, dm, id, "👋")

      assert {:ok, [user_id], false} = reactors(conn, ctx.owner, dm, id, "👋")
      assert user_id == ctx.user_id

      assert {:error, "permission_denied", _, _} =
               unreact_of(conn, ctx.owner, dm, id, "👋", ctx.user_id)

      assert {:error, "permission_denied", _, _} = clear(conn, ctx.owner, dm, id, "")
      assert {:ok, %{pts: pts}} = unreact_of(conn, ctx.user, dm, id, "👋", ctx.user_id)
      assert pts > 0
    end
  end

  test "личный канал: реакции и закреп обоим; после блокировки ставить нельзя, снять своё можно",
       %{conn: conn, port: port} = ctx do
    {owner_client, _, _} = sync(port, ctx.owner)

    {:ok, %{channel: %{channel_id: dm}}} =
      call(
        conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %D.OpenDirectChannelRequest{user_id: ctx.user_id},
        token: ctx.owner
      )

    send = %M.SendMessageRequest{channel_id: dm, content: "привет", nonce: 7}
    {:ok, sent} = call(conn, @messages, "SendMessage", send, token: ctx.owner)
    id = sent.message.message_id

    {:ok, %{pts: pts}} = react(conn, ctx.user, dm, id, "👋")
    assert pts == sent.pts + 1
    {owner_client, seq, got} = event(owner_client, :reaction_updated)
    assert seq > 0

    assert %GW.ReactionUpdated{guild_id: 0, channel_id: ^dm, emoji: "👋", count: 1, pts: ^pts} =
             got

    {:ok, %{pts: 0}} = react(conn, ctx.user, dm, id, "👋")

    {:ok, %{pts: pinned_pts}} = pin(conn, ctx.user, dm, id)

    {_owner_client, _, %GW.PinUpdated{guild_id: 0, pts: ^pinned_pts}} =
      event(owner_client, :pin_updated)

    {:ok, list} = pinned(conn, ctx.owner, dm)
    assert [%{message_id: ^id} = m] = list.messages
    assert summary(m) == [{"👋", 1, false}]
    assert list.members == []

    # Догонка личного канала.
    got = changes(conn, ctx.owner, dm, sent.pts)
    assert [%{kind: {:upserted, %{message_id: ^id, pinned_at_ms: at}}}] = got.changes
    assert at > 0
    assert got.pts == pinned_pts

    block = %R.SetBlockedRequest{user_id: ctx.user_id, blocked: true}

    {:ok, _} =
      call(conn, "kitsulan.relationship.v1.RelationshipService", "SetBlocked", block,
        token: ctx.owner
      )

    # Блокировка в любую сторону: новое не доставляется, своё снимается.
    assert {:error, "permission_denied", _, _} = react(conn, ctx.user, dm, id, "🙂")
    assert {:error, "permission_denied", _, _} = react(conn, ctx.owner, dm, id, "🙂")
    assert {:error, "permission_denied", _, _} = pin(conn, ctx.owner, dm, id)
    assert {:ok, %{pts: removed}} = unreact(conn, ctx.user, dm, id, "👋")
    assert removed > 0
    assert {:ok, %{pts: unpinned}} = unpin(conn, ctx.owner, dm, id)
    assert unpinned > 0
  end
end
