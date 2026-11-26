defmodule KitsulanWeb.ReviewDecisionsTest do
  @moduledoc """
  Ш4.5 — решения по разбору критики Discord: публичный архив (Р40, Р47),
  NSFW и настройки аккаунта (Р41, Р46), история правок (Р42, Р48),
  медленный режим и пауза инвайтов (Р44).
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages
  alias Kitsulan.Messages.Revision
  alias Kitsulan.Repo
  alias Kitsulan.Settings.V1, as: S

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"
  @settings "kitsulan.settings.v1.SettingsService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp update_channel(conn, ctx, token, fields) do
    request =
      struct!(G.UpdateChannelRequest, [guild_id: ctx.guild_id, channel_id: ctx.public] ++ fields)

    call(conn, @guilds, "UpdateChannel", request, token: token)
  end

  defp grant(conn, ctx, permissions) do
    create = %G.CreateRoleRequest{
      guild_id: ctx.guild_id,
      name: "модераторы",
      permissions: Permissions.mask(permissions)
    }

    {:ok, %{role: role}} = call(conn, @guilds, "CreateRole", create, token: ctx.owner)

    give = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      replace_roles: true,
      role_ids: [role.role_id]
    }

    {:ok, _} = call(conn, @guilds, "UpdateMember", give, token: ctx.owner)
  end

  defp send_message(conn, ctx, token, content, nonce \\ 0) do
    request = %M.SendMessageRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.public,
      content: content,
      nonce: nonce
    }

    call(conn, @messages, "SendMessage", request, token: token)
  end

  test "отметки канала: NSFW и медленный режим — manage_channels, архив — manage_guild",
       %{conn: conn, port: port} = ctx do
    {fox, _, _} = identify(port, ctx.user)

    {:ok, %{channel: channel}} =
      update_channel(conn, ctx, ctx.owner, nsfw: true, slowmode_ms: 2_000)

    assert {channel.nsfw, channel.slowmode_ms} == {true, 2_000}

    {_fox, %GW.ServerFrame{kind: {:event, %{kind: {:channel_updated, %{channel: seen}}}}}} =
      next_event(fox)

    assert seen.nsfw

    assert {:error, "permission_denied", _, _} = update_channel(conn, ctx, ctx.user, nsfw: false)

    # Модератор каналов ставит отметки, но не открывает архив.
    grant(conn, ctx, [:view_channel, :send_messages, :manage_channels])
    {:ok, _} = update_channel(conn, ctx, ctx.user, nsfw: false)

    assert {:error, "permission_denied", _, _} =
             update_channel(conn, ctx, ctx.user, public_archive: :PUBLIC_ARCHIVE_MODE_FROM_NOW)

    before = System.os_time(:millisecond)

    {:ok, %{channel: %{public_archive: archive}}} =
      update_channel(conn, ctx, ctx.owner, public_archive: :PUBLIC_ARCHIVE_MODE_FROM_NOW)

    assert archive.enabled and archive.since_ms >= before

    {:ok, %{channel: %{public_archive: archive}}} =
      update_channel(conn, ctx, ctx.owner, public_archive: :PUBLIC_ARCHIVE_MODE_WHOLE_HISTORY)

    assert {archive.enabled, archive.since_ms} == {true, 0}

    {:ok, %{channel: %{public_archive: archive}}} =
      update_channel(conn, ctx, ctx.owner, public_archive: :PUBLIC_ARCHIVE_MODE_OFF)

    refute archive.enabled

    assert {:error, "invalid_argument", %{field_violations: [%{field: "slowmode_ms"}]}, _} =
             update_channel(conn, ctx, ctx.owner, slowmode_ms: 6 * 3_600_000 + 1)
  end

  test "медленный режим: раньше срока — RATE_LIMITED канала; повтор по nonce и модератор — свободно",
       %{conn: conn} = ctx do
    {:ok, _} = update_channel(conn, ctx, ctx.owner, slowmode_ms: 60_000)

    {:ok, first} = send_message(conn, ctx, ctx.user, "раз", 501)

    assert {:error, "resource_exhausted", error, _} = send_message(conn, ctx, ctx.user, "два")
    assert error.retry_after_ms > 0 and error.retry_after_ms <= 60_000

    assert {error.rate_limit_scope, error.rate_limit_scope_id} ==
             {:RATE_LIMIT_SCOPE_CHANNEL, ctx.public}

    # Повтор из офлайн-очереди — то же сообщение, а не новое.
    {:ok, again} = send_message(conn, ctx, ctx.user, "раз", 501)
    assert again.message.message_id == first.message.message_id

    # У владельца все права — режим его не держит.
    {:ok, _} = send_message(conn, ctx, ctx.owner, "раз")
    {:ok, _} = send_message(conn, ctx, ctx.owner, "два")

    # Срок короче прошедшего — снова можно.
    {:ok, _} = update_channel(conn, ctx, ctx.owner, slowmode_ms: 100)
    Process.sleep(150)
    {:ok, _} = send_message(conn, ctx, ctx.user, "два")
  end

  test "пауза инвайтов: вступить и зарегистрироваться нельзя, превью показывает паузу",
       %{conn: conn} = ctx do
    invite = %G.CreateInviteRequest{guild_id: ctx.guild_id}

    {:ok, %{invite: %{code: code}}} =
      call(conn, @guilds, "CreateInvite", invite, token: ctx.owner)

    pause = fn token, paused ->
      request = %G.UpdateGuildRequest{guild_id: ctx.guild_id, invites_paused: paused}
      call(conn, @guilds, "UpdateGuild", request, token: token)
    end

    assert {:error, "permission_denied", _, _} = pause.(ctx.user, true)
    {:ok, %{guild: %{invites_paused: true}}} = pause.(ctx.owner, true)

    {:ok, %{preview: preview}} =
      call(conn, @guilds, "GetInvite", %G.GetInviteRequest{code: code})

    assert preview.guild.invites_paused

    register = %Id.RegisterRequest{
      handle: "wolf",
      password: "пароль-волка",
      instance_invite: code
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)

    # Участников пауза не касается.
    {:ok, _} = send_message(conn, ctx, ctx.user, "я всё ещё здесь")

    # Снята — вступление снова работает; поставлена — и вступить по инвайту нельзя.
    {:ok, _} = pause.(ctx.owner, false)
    {:ok, wolf} = call(conn, "kitsulan.identity.v1.IdentityService", "Register", register)

    leave = %G.LeaveGuildRequest{guild_id: ctx.guild_id}
    {:ok, _} = call(conn, @guilds, "LeaveGuild", leave, token: wolf.session.token)

    {:ok, _} = pause.(ctx.owner, true)
    join = %G.JoinByInviteRequest{code: code}

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "JoinByInvite", join, token: wolf.session.token)
  end

  test "история правок: от старых к новым, без текущего, видят читающие канал, удаление уносит",
       %{conn: conn} = ctx do
    {:ok, sent} = send_message(conn, ctx, ctx.user, "раз")
    id = sent.message.message_id

    edit = fn content ->
      request = %M.EditMessageRequest{
        guild_id: ctx.guild_id,
        channel_id: ctx.public,
        message_id: id,
        content: content
      }

      {:ok, %{applied: true}} = call(conn, @messages, "EditMessage", request, token: ctx.user)
    end

    edit.("два")
    edit.("три")
    # Тот же текст — не новая версия.
    edit.("три")

    revisions = fn token, channel ->
      request = %M.GetMessageRevisionsRequest{
        guild_id: ctx.guild_id,
        channel_id: channel,
        message_id: id
      }

      call(conn, @messages, "GetMessageRevisions", request, token: token)
    end

    {:ok, %{revisions: list}} = revisions.(ctx.owner, ctx.public)
    assert Enum.map(list, & &1.content) == ["раз", "два"]
    assert Enum.map(list, & &1.created_at_ms) == Enum.sort(Enum.map(list, & &1.created_at_ms))

    # Чужой канал — как несуществующее сообщение.
    assert {:error, "not_found", _, _} = revisions.(ctx.owner, ctx.secret)

    delete = %M.DeleteMessagesRequest{
      guild_id: ctx.guild_id,
      channel_id: ctx.public,
      message_ids: [id]
    }

    {:ok, _} = call(conn, @messages, "DeleteMessages", delete, token: ctx.user)

    assert {:error, "not_found", _, _} = revisions.(ctx.owner, ctx.public)
    refute Repo.exists?(from r in Revision, where: r.message_id == ^id)
  end

  test "история правок хранит не больше 100 версий", %{conn: conn} = ctx do
    {:ok, sent} = send_message(conn, ctx, ctx.user, "v0")
    id = sent.message.message_id

    for i <- 1..101 do
      {:ok, %{applied: true}} =
        Messages.edit_message(ctx.guild_id, ctx.user_id, ctx.public, id, "v#{i}", 0)
    end

    {:ok, list} = Messages.revisions(ctx.guild_id, ctx.user_id, ctx.public, id)
    assert length(list) == 100
    assert {hd(list).content, List.last(list).content} == {"v1", "v100"}
  end

  test "настройки аккаунта: NSFW по умолчанию, по времени, на все устройства, в Ready",
       %{conn: conn, port: port} = ctx do
    {desk, ready, _} = identify(port, ctx.user)
    assert ready.user_settings.nsfw_display == :NSFW_DISPLAY_UNSPECIFIED

    set = fn display, at ->
      request = %S.SetUserSettingsRequest{nsfw_display: display, issued_at_ms: at}
      call(conn, @settings, "SetUserSettings", request, token: ctx.user)
    end

    now = System.os_time(:millisecond)
    {:ok, %{applied: true}} = set.(:NSFW_DISPLAY_SHOW, now - 1_000)

    {_desk, %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {:user_settings_updated, e}}}}} =
      next_event(desk)

    assert seq > 0 and e.settings.nsfw_display == :NSFW_DISPLAY_SHOW

    {:ok, %{applied: false, settings: current}} = set.(:NSFW_DISPLAY_HIDE, now - 5_000)
    assert current.nsfw_display == :NSFW_DISPLAY_SHOW

    assert {:error, "invalid_argument", _, _} = set.(9, now)

    {_phone, ready, _} = identify(port, ctx.user)
    assert ready.user_settings.nsfw_display == :NSFW_DISPLAY_SHOW

    # Одновременно с десяти устройств — побеждает самое позднее действие.
    displays = [:NSFW_DISPLAY_WARN, :NSFW_DISPLAY_HIDE]

    1..10
    |> Enum.map(fn i ->
      Task.async(fn -> set.(Enum.at(displays, rem(i, 2)), now - 500 + i) end)
    end)
    |> Enum.each(&Task.await/1)

    assert Kitsulan.Settings.user_settings(ctx.user_id).nsfw_display == :warn
  end
end
