defmodule KitsulanWeb.GuildVanityTest do
  @moduledoc """
  Свой адрес сообщества (Р364, паритет 2.3): правила кода, `manage_guild`, вступление и регистрация по
  адресу как по инвайту, пауза инвайтов, смена и освобождение адреса, журнал действий.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp set(conn, token, guild_id, code) do
    request = %G.SetVanityCodeRequest{guild_id: guild_id, code: code}
    call(conn, @guilds, "SetVanityCode", request, token: token)
  end

  defp vanity(conn, token, guild_id) do
    call(conn, @guilds, "GetVanityCode", %G.GetVanityCodeRequest{guild_id: guild_id},
      token: token
    )
  end

  defp field_reason(conn, ctx, code) do
    {:error, "invalid_argument", %{field_violations: [%{field: "code", reason: reason}]}, _} =
      set(conn, ctx.owner, ctx.guild_id, code)

    reason
  end

  defp register(conn, username, code) do
    request = %Id.RegisterRequest{
      username: username,
      password: "пароль-#{username}",
      instance_invite: code
    }

    call(conn, "kitsulan.identity.v1.IdentityService", "Register", request)
  end

  defp guild(conn, token, name) do
    {:ok, %{guild: guild}} =
      call(conn, @guilds, "CreateGuild", %G.CreateGuildRequest{name: name}, token: token)

    guild.guild_id
  end

  test "правила кода и права", %{conn: conn} = ctx do
    assert field_reason(conn, ctx, "a") == :FIELD_REASON_TOO_SHORT
    assert field_reason(conn, ctx, String.duplicate("a", 33)) == :FIELD_REASON_TOO_LONG
    assert field_reason(conn, ctx, "-нора") == :FIELD_REASON_BAD_FORMAT
    assert field_reason(conn, ctx, "fox-") == :FIELD_REASON_BAD_FORMAT

    # Читается как обычный код приглашения (без дефиса и регистра, O → 0).
    assert field_reason(conn, ctx, "abcde-fghok") == :FIELD_REASON_NOT_ALLOWED

    assert {:error, "permission_denied", _, _} = set(conn, ctx.user, ctx.guild_id, "fox-den")
    assert {:error, "permission_denied", _, _} = vanity(conn, ctx.user, ctx.guild_id)

    # Регистр и пробелы по краям не важны; сохраняется строчными.
    assert {:ok, %{code: "fox-den"}} = set(conn, ctx.owner, ctx.guild_id, "  Fox-Den ")
    assert {:ok, %{code: "fox-den", uses: 0}} = vanity(conn, ctx.owner, ctx.guild_id)

    # Адрес не в списке инвайтов и так не отзывается.
    {:ok, %{invites: invites}} =
      call(conn, @guilds, "ListInvites", %G.ListInvitesRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    refute Enum.any?(invites, &(&1.code == "fox-den"))

    assert {:error, "not_found", _, _} =
             call(conn, @guilds, "RevokeInvite", %G.RevokeInviteRequest{code: "fox-den"},
               token: ctx.owner
             )

    # Занят другим сообществом.
    other = guild(conn, ctx.user, "Чужая")

    assert {:error, "already_exists", %{reason: :ERROR_REASON_VANITY_CODE_TAKEN} = error, _} =
             set(conn, ctx.user, other, "FOX-DEN")

    assert [%{field: "code", reason: :FIELD_REASON_TAKEN}] = error.field_violations
    assert {:ok, %{code: ""}} = vanity(conn, ctx.user, other)
  end

  test "вступление и регистрация по адресу, пауза, смена, удаление сообщества; журнал",
       %{conn: conn} = ctx do
    {:ok, _} = set(conn, ctx.owner, ctx.guild_id, "nora")

    {:ok, %{invite: %{code: "nora", inviter_id: 0}, preview: %{guild: guild}}} =
      call(conn, @guilds, "GetInvite", %G.GetInviteRequest{code: "NORA"})

    assert {guild.guild_id, guild.vanity_code} == {ctx.guild_id, "nora"}

    # Регистрация по адресу — как по инвайту сообщества (Р28).
    {:ok, wolf} = register(conn, "wolf", "Nora")
    assert ctx.guild_id in Kitsulan.Guilds.member_guild_ids(wolf.user.user_id)

    # Пауза инвайтов действует и на адрес.
    leave = %G.LeaveGuildRequest{guild_id: ctx.guild_id}
    {:ok, _} = call(conn, @guilds, "LeaveGuild", leave, token: wolf.session.token)
    pause = %G.UpdateGuildRequest{guild_id: ctx.guild_id, invites_paused: true}
    {:ok, _} = call(conn, @guilds, "UpdateGuild", pause, token: ctx.owner)
    join = %G.JoinByInviteRequest{code: "nora"}

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "JoinByInvite", join, token: wolf.session.token)

    {:ok, _} =
      call(conn, @guilds, "UpdateGuild", %{pause | invites_paused: false}, token: ctx.owner)

    {:ok, _} = call(conn, @guilds, "JoinByInvite", join, token: wolf.session.token)
    assert {:ok, %{code: "nora", uses: 2}} = vanity(conn, ctx.owner, ctx.guild_id)

    # Новый адрес заменяет прежний: прежний не работает, счёт — заново.
    {:ok, _} = set(conn, ctx.owner, ctx.guild_id, "nora-2")

    assert {:error, "not_found", _, _} =
             call(conn, @guilds, "GetInvite", %G.GetInviteRequest{code: "nora"})

    assert {:ok, %{code: "nora-2", uses: 0}} = vanity(conn, ctx.owner, ctx.guild_id)

    search = %G.SearchMembersRequest{guild_id: ctx.guild_id, invite_codes: ["nora"]}

    assert {:ok, %{total: 1, join_info: [source]}} =
             call(conn, @guilds, "SearchMembers", search, token: ctx.owner)

    assert {source.user_id, source.source, source.invite_code, source.inviter_id} ==
             {wolf.user.user_id, :MEMBER_JOIN_SOURCE_VANITY, "nora", 0}

    # Удалённое сообщество освобождает адрес.
    other = guild(conn, ctx.user, "Чужая")

    {:ok, _} =
      call(conn, @guilds, "DeleteGuild", %G.DeleteGuildRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    assert {:ok, %{code: "nora-2"}} = set(conn, ctx.user, other, "nora-2")

    # Пустой код убирает адрес.
    assert {:ok, %{code: ""}} = set(conn, ctx.user, other, "")

    assert {:error, "not_found", _, _} =
             call(conn, @guilds, "GetInvite", %G.GetInviteRequest{code: "nora-2"})

    {:ok, %{entries: [removed, added | _]}} =
      call(conn, @guilds, "ListAuditLog", %G.ListAuditLogRequest{guild_id: other},
        token: ctx.user
      )

    for {entry, old, new} <- [{removed, ~s("nora-2"), ""}, {added, "", ~s("nora-2")}] do
      assert %{action: :AUDIT_ACTION_GUILD_UPDATE} = entry

      assert %{old_json: ^old, new_json: ^new} =
               Enum.find(entry.changes, &(&1.key == "vanity_code"))
    end
  end
end
