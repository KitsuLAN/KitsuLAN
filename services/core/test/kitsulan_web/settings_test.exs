defmodule KitsulanWeb.SettingsTest do
  @moduledoc "Ш4.4: уведомления по гильдиям (Р45) — офлайн-действие по времени (Р23)."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.{Guilds, Messages, Settings}
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Settings.V1, as: S
  alias KitsulanWeb.GatewayClient, as: Client

  @settings "kitsulan.settings.v1.SettingsService"
  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp set(conn, token, fields) do
    request = struct!(S.SetNotificationSettingsRequest, fields)
    call(conn, @settings, "SetNotificationSettings", request, token: token)
  end

  defp now, do: System.os_time(:millisecond)

  test "настройка гильдии: ответ, событие второму устройству, Ready",
       %{conn: conn, port: port} = ctx do
    {desk, _, _} = sync(port, ctx.user)

    {:ok, %{applied: true, settings: s}} =
      set(conn, ctx.user,
        guild_id: ctx.guild_id,
        level: :NOTIFICATION_LEVEL_MENTIONS,
        suppress_everyone: true,
        issued_at_ms: now()
      )

    assert {s.guild_id, s.channel_id, s.level} ==
             {ctx.guild_id, 0, :NOTIFICATION_LEVEL_MENTIONS}

    assert s.suppress_everyone and not s.suppress_roles and s.updated_at_ms > 0

    # Долговечное событие: с seq, после разрыва — повтором.
    {_desk,
     %GW.ServerFrame{seq: seq, kind: {:event, %{kind: {:notification_settings_updated, e}}}}} =
      next_event(desk)

    assert seq > 0 and e.settings == s

    {_phone, ready, _} = sync(port, ctx.user)
    assert ready.notification_settings == [s]
  end

  test "индикатор наследуется отдельно от уведомлений, переживает старый клиент и синхронизируется",
       %{conn: conn, port: port} = ctx do
    {desk, _, _} = sync(port, ctx.user)
    at = now() - 5000
    target = [guild_id: ctx.guild_id, channel_id: ctx.public]

    {:ok, %{settings: s}} =
      set(
        conn,
        ctx.user,
        target ++
          [
            level: :NOTIFICATION_LEVEL_ALL,
            unread_badges: :NOTIFICATION_LEVEL_NONE,
            issued_at_ms: at
          ]
      )

    assert s.level == :NOTIFICATION_LEVEL_ALL
    assert s.unread_badges == :NOTIFICATION_LEVEL_NONE

    {_, %GW.ServerFrame{kind: {:event, %{kind: {:notification_settings_updated, e}}}}} =
      next_event(desk)

    assert e.settings == s

    {:ok, %{settings: legacy}} =
      set(conn, ctx.user, target ++ [muted: true, issued_at_ms: at + 1])

    assert legacy.unread_badges == :NOTIFICATION_LEVEL_NONE

    {:ok, %{settings: guild}} =
      set(conn, ctx.user, guild_id: ctx.guild_id, hide_unread_badge: true)

    assert guild.unread_badges == :NOTIFICATION_LEVEL_MENTIONS
    {_, ready, _} = sync(port, ctx.user)
    assert Enum.sort_by(ready.notification_settings, & &1.channel_id) == [guild, legacy]

    {:ok, %{settings: reset}} =
      set(
        conn,
        ctx.user,
        target ++ [unread_badges: :NOTIFICATION_LEVEL_UNSPECIFIED, issued_at_ms: at + 2]
      )

    assert reset.unread_badges == :NOTIFICATION_LEVEL_UNSPECIFIED

    assert {:ok, %{applied: false, settings: ^reset}} =
             set(
               conn,
               ctx.user,
               target ++ [unread_badges: :NOTIFICATION_LEVEL_NONE, issued_at_ms: at]
             )

    assert {:error, "invalid_argument", _, _} = set(conn, ctx.user, target ++ [unread_badges: 99])
  end

  test "скрытый индикатор не подтверждает чтение, AckRead приходит другому устройству",
       %{conn: conn, port: port} = ctx do
    {:ok, _} =
      set(conn, ctx.user,
        guild_id: ctx.guild_id,
        channel_id: ctx.public,
        unread_badges: :NOTIFICATION_LEVEL_NONE
      )

    sent = say(conn, ctx.owner, ctx.public, "прочти <@#{ctx.user_id}>")
    {client, ready, _} = sync(port, ctx.user)

    assert %{unread_count: 1, mention_count: 1} =
             Enum.find(ready.read_states, &(&1.channel_id == ctx.public))

    ack = %M.AckReadRequest{channel_id: ctx.public, message_id: sent.message.message_id}
    {:ok, _} = call(conn, "kitsulan.message.v1.MessageService", "AckRead", ack, token: ctx.user)

    {_, %GW.ServerFrame{kind: {:event, %{kind: {:read_state_updated, updated}}}}} =
      next_event(client)

    assert updated.read_state.channel_id == ctx.public
    assert {updated.read_state.unread_count, updated.read_state.mention_count} == {0, 0}
  end

  test "по времени действия: старое не применяется, будущее — время сервера",
       %{conn: conn} = ctx do
    at = now() - 10_000
    target = [guild_id: ctx.guild_id, channel_id: ctx.public]

    {:ok, %{applied: true}} = set(conn, ctx.user, target ++ [muted: true, issued_at_ms: at])

    # Запоздавшее офлайн-действие с другого устройства.
    {:ok, %{applied: false, settings: current}} =
      set(conn, ctx.user, target ++ [muted: false, issued_at_ms: at - 5_000])

    assert current.muted and current.updated_at_ms == at

    # Повтор того же действия безвреден.
    {:ok, %{applied: true}} = set(conn, ctx.user, target ++ [muted: true, issued_at_ms: at])

    # Убежавшие на час часы: записано время сервера, а не час вперёд.
    {:ok, %{applied: true, settings: future}} =
      set(conn, ctx.user, target ++ [muted: false, issued_at_ms: now() + 3_600_000])

    assert future.updated_at_ms <= now()

    # Возврат всего по умолчанию — строка остаётся и хранит время.
    {:ok, %{applied: true, settings: reset}} = set(conn, ctx.user, target ++ [issued_at_ms: 0])
    assert {reset.muted, reset.level} == {false, :NOTIFICATION_LEVEL_UNSPECIFIED}

    {:ok, %{applied: false}} =
      set(conn, ctx.user, target ++ [muted: true, issued_at_ms: reset.updated_at_ms - 1])
  end

  test "проверки: чужое и невидимое — NOT_FOUND, флаги гильдии у канала и уровень — INVALID_ARGUMENT",
       %{conn: conn} = ctx do
    assert {:error, "not_found", _, _} =
             set(conn, ctx.user, guild_id: ctx.guild_id, channel_id: ctx.secret)

    {:ok, %{guild: alien}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: "Чужая"}, token: ctx.user)

    assert {:error, "not_found", _, _} = set(conn, ctx.owner, guild_id: alien.guild_id)

    assert {:error, "invalid_argument", %{field_violations: [%{field: "suppress_everyone"}]}, _} =
             set(conn, ctx.user,
               guild_id: ctx.guild_id,
               channel_id: ctx.public,
               suppress_everyone: true
             )

    assert {:error, "invalid_argument", %{field_violations: [%{field: "level"}]}, _} =
             set(conn, ctx.user, guild_id: ctx.guild_id, level: 9)
  end

  test "вид списка — у аккаунта: свёрнутая категория и скрытые заглушённые, по времени, всем устройствам",
       %{conn: conn, port: port} = ctx do
    {desk, _, _} = sync(port, ctx.user)
    at = now() - 10_000

    {:ok, %{applied: true, settings: row}} =
      set(conn, ctx.user,
        guild_id: ctx.guild_id,
        channel_id: ctx.public,
        collapsed: true,
        issued_at_ms: at
      )

    assert row.collapsed

    {:ok, %{applied: true, settings: guild_row}} =
      set(conn, ctx.user, guild_id: ctx.guild_id, hide_muted_channels: true, issued_at_ms: at)

    assert guild_row.hide_muted_channels and not guild_row.collapsed

    # За каждым изменением — версия потока аккаунта, подряд (Р87).
    {desk, %GW.ServerFrame{kind: {:event, %{kind: {:notification_settings_updated, e1}}}}} =
      next_event(desk)

    {desk, %GW.ServerFrame{kind: {:event, %{kind: {:stream_version, v1}}}}} = next_event(desk)

    {desk, %GW.ServerFrame{kind: {:event, %{kind: {:notification_settings_updated, e2}}}}} =
      next_event(desk)

    {_desk, %GW.ServerFrame{kind: {:event, %{kind: {:stream_version, v2}}}}} = next_event(desk)

    assert {e1.settings, e2.settings} == {row, guild_row}
    assert {v1.kind, v1.id, v2.version} == {:STREAM_KIND_ACCOUNT, ctx.user_id, v1.version + 1}

    # Запоздавшее офлайн-действие не разворачивает категорию.
    {:ok, %{applied: false, settings: still}} =
      set(conn, ctx.user,
        guild_id: ctx.guild_id,
        channel_id: ctx.public,
        collapsed: false,
        issued_at_ms: at - 1
      )

    assert still.collapsed

    {_phone, ready, _} = sync(port, ctx.user)
    assert Enum.sort_by(ready.notification_settings, & &1.channel_id) == [guild_row, row]

    # Свёрнутость — только у канала, скрытие заглушённых — только у гильдии.
    assert {:error, "invalid_argument", %{field_violations: [%{field: "collapsed"}]}, _} =
             set(conn, ctx.user, guild_id: ctx.guild_id, collapsed: true)

    assert {:error, "invalid_argument", %{field_violations: [%{field: "hide_muted_channels"}]}, _} =
             set(conn, ctx.user,
               guild_id: ctx.guild_id,
               channel_id: ctx.public,
               hide_muted_channels: true
             )

    # У личного канала нет ни того, ни другого.
    request = %Kitsulan.Direct.V1.OpenDirectChannelRequest{user_id: ctx.owner_id}

    {:ok, %{channel: dm}} =
      call(conn, "kitsulan.direct.v1.DirectService", "OpenDirectChannel", request,
        token: ctx.user
      )

    assert {:error, "invalid_argument", %{field_violations: [%{field: "collapsed"}]}, _} =
             set(conn, ctx.user, guild_id: 0, channel_id: dm.channel_id, collapsed: true)
  end

  test "отключённые @everyone и роли не растят упоминания, прямое — растит",
       %{conn: conn} = ctx do
    create_role = %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "лисы"}
    {:ok, %{role: role}} = call(conn, @guilds, "CreateRole", create_role, token: ctx.owner)

    give = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      replace_roles: true,
      role_ids: [role.role_id]
    }

    {:ok, _} = call(conn, @guilds, "UpdateMember", give, token: ctx.owner)

    suppress = fn on ->
      {:ok, %{applied: true}} =
        set(conn, ctx.user,
          guild_id: ctx.guild_id,
          suppress_everyone: on,
          suppress_roles: on,
          issued_at_ms: 0
        )
    end

    mentions = fn ->
      {:ok, view} = Messages.read_state(ctx.guild_id, ctx.user_id, ctx.public)
      view.mention_count
    end

    suppress.(true)
    say(conn, ctx.owner, ctx.public, "@everyone сбор")
    say(conn, ctx.owner, ctx.public, "<@&#{role.role_id}> к ноге")
    assert mentions.() == 0

    say(conn, ctx.owner, ctx.public, "<@#{ctx.user_id}> лично")
    assert mentions.() == 1

    # Пересчёт при прочитанном — по текущим настройкам.
    ack = %M.AckReadRequest{channel_id: ctx.public, message_id: 0}

    {:ok, %{read_state: %{mention_count: 1}}} =
      call(conn, "kitsulan.message.v1.MessageService", "AckRead", ack, token: ctx.user)

    suppress.(false)

    {:ok, %{read_state: %{mention_count: 3}}} =
      call(conn, "kitsulan.message.v1.MessageService", "AckRead", ack, token: ctx.user)
  end

  test "удаление канала и выход из гильдии уносят настройки", %{conn: conn} = ctx do
    {:ok, _} = set(conn, ctx.user, guild_id: ctx.guild_id, suppress_roles: true)
    {:ok, _} = set(conn, ctx.user, guild_id: ctx.guild_id, channel_id: ctx.public, muted: true)
    assert length(Settings.notification_settings(ctx.user_id)) == 2

    delete = %G.DeleteChannelRequest{guild_id: ctx.guild_id, channel_id: ctx.public}
    {:ok, _} = call(conn, @guilds, "DeleteChannel", delete, token: ctx.owner)
    assert [%{channel_id: nil}] = Settings.notification_settings(ctx.user_id)

    leave = %G.LeaveGuildRequest{guild_id: ctx.guild_id}
    {:ok, _} = call(conn, @guilds, "LeaveGuild", leave, token: ctx.user)
    assert Settings.notification_settings(ctx.user_id) == []

    {:ok, state} = Guilds.state(ctx.guild_id)
    refute Map.has_key?(state.mention_filters, ctx.user_id)
  end

  test "уровень гильдии по умолчанию ставит администратор", %{conn: conn, port: port} = ctx do
    {fox, _, _} = sync(port, ctx.user)

    update = %G.UpdateGuildRequest{
      guild_id: ctx.guild_id,
      default_notification_level: :NOTIFICATION_LEVEL_MENTIONS
    }

    {:ok, %{guild: guild}} = call(conn, @guilds, "UpdateGuild", update, token: ctx.owner)
    assert guild.default_notification_level == :NOTIFICATION_LEVEL_MENTIONS

    {_fox, %GW.ServerFrame{kind: {:event, %{kind: {:guild_updated, %{guild: seen}}}}}} =
      next_event(fox)

    assert seen.default_notification_level == :NOTIFICATION_LEVEL_MENTIONS

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "UpdateGuild", update, token: ctx.user)

    Client.close(fox)
  end
end
