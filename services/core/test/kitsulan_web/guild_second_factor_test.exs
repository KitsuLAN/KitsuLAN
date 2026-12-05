defmodule KitsulanWeb.GuildSecondFactorTest do
  @moduledoc """
  Требование второго фактора от модераторов (Р364, паритет 2.3): включает владелец со своим вторым фактором и
  подтверждением; у модератора без второго фактора сняты права модерации (та же маска, что у тайм-аута),
  администратор — не администратор; включил код из приложения — права вернулись, сессии — разница видимого.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.Identity.Totp
  alias Kitsulan.Identity.V1, as: Id
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp require_factor(conn, ctx, required, password \\ "пароль-владельца") do
    request = %G.SetSecondFactorRequiredRequest{
      guild_id: ctx.guild_id,
      required: required,
      confirmation: {:password, password}
    }

    call(conn, @guilds, "SetSecondFactorRequired", request, token: ctx.owner)
  end

  defp enable_totp(conn, token, password) do
    secret = :crypto.strong_rand_bytes(20)

    request = %Id.EnableTotpRequest{
      secret: Totp.encode_secret(secret),
      code: Totp.code(secret, Totp.step(System.os_time(:second))),
      confirmation: {:password, password}
    }

    {:ok, _} =
      call(conn, "kitsulan.identity.v1.IdentityService", "EnableTotp", request, token: token)
  end

  defp event(client, kind) do
    {client, %GW.ServerFrame{kind: {:event, %{kind: {^kind, event}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {^kind, _}}}}, &1),
        2_000
      )

    {client, event}
  end

  defp grant(conn, ctx, permissions) do
    create = %G.CreateRoleRequest{
      guild_id: ctx.guild_id,
      name: "Стража",
      permissions: Permissions.mask(permissions)
    }

    {:ok, %{role: role}} = call(conn, @guilds, "CreateRole", create, token: ctx.owner)

    request = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      replace_roles: true,
      role_ids: [role.role_id]
    }

    {:ok, _} = call(conn, @guilds, "UpdateMember", request, token: ctx.owner)
  end

  defp verdict(conn, ctx, permission) do
    request = %G.ExplainPermissionsRequest{guild_id: ctx.guild_id, user_id: ctx.user_id}

    {:ok, %{permissions: verdicts}} =
      call(conn, @guilds, "ExplainPermissions", request, token: ctx.owner)

    Enum.find(verdicts, &(&1.permission == permission))
  end

  test "включает только владелец, со своим вторым фактором и подтверждением",
       %{conn: conn} = ctx do
    assert {:error, "failed_precondition", %{reason: :ERROR_REASON_SECOND_FACTOR_REQUIRED}, _} =
             require_factor(conn, ctx, true)

    enable_totp(conn, ctx.owner, "пароль-владельца")

    assert {:error, "permission_denied", %{field_violations: [%{field: "password"}]}, _} =
             require_factor(conn, ctx, true, "не-тот")

    request = %G.SetSecondFactorRequiredRequest{
      guild_id: ctx.guild_id,
      required: true,
      confirmation: {:password, "пароль-лисы"}
    }

    assert {:error, "permission_denied", _, _} =
             call(conn, @guilds, "SetSecondFactorRequired", request, token: ctx.user)

    assert {:ok, %{guild: %{second_factor_required: true}}} = require_factor(conn, ctx, true)
    assert {:ok, %{guild: %{second_factor_required: false}}} = require_factor(conn, ctx, false)

    {:ok, %{entries: [off, on | _]}} =
      call(conn, @guilds, "ListAuditLog", %G.ListAuditLogRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    for {entry, old, new} <- [{off, "true", "false"}, {on, "false", "true"}] do
      assert %{action: :AUDIT_ACTION_GUILD_UPDATE} = entry

      assert %{old_json: ^old, new_json: ^new} =
               Enum.find(entry.changes, &(&1.key == "second_factor_required"))
    end
  end

  test "без второго фактора права модерации сняты; включил код — вернулись",
       %{conn: conn, port: port} = ctx do
    grant(conn, ctx, [:administrator])
    enable_totp(conn, ctx.owner, "пароль-владельца")
    {fox, _, _} = sync(port, ctx.user)

    # Администратор видит и закрытый канал; требование — не администратор, закрытый скрыт.
    {:ok, _} = require_factor(conn, ctx, true)
    secret = ctx.secret
    {fox, %{channel_id: ^secret}} = event(fox, :channel_deleted)

    assert %{allowed: false, source: :PERMISSION_SOURCE_SECOND_FACTOR_REQUIRED} =
             verdict(conn, ctx, :PERMISSION_KICK_MEMBERS)

    assert %{allowed: false, source: :PERMISSION_SOURCE_SECOND_FACTOR_REQUIRED} =
             verdict(conn, ctx, :PERMISSION_ADMINISTRATOR)

    # Писать может: права общаться не сняты.
    assert %{allowed: true} = verdict(conn, ctx, :PERMISSION_SEND_MESSAGES)

    kick = %G.KickMemberRequest{guild_id: ctx.guild_id, user_id: ctx.owner_id}

    assert {:error, "permission_denied", %{reason: :ERROR_REASON_SECOND_FACTOR_REQUIRED}, _} =
             call(
               conn,
               @guilds,
               "UpdateGuild",
               %G.UpdateGuildRequest{guild_id: ctx.guild_id, name: "Лисья"},
               token: ctx.user
             )

    assert {:error, "permission_denied", %{reason: :ERROR_REASON_SECOND_FACTOR_REQUIRED}, _} =
             call(conn, @guilds, "KickMember", kick, token: ctx.user)

    # Код из приложения — объявление о способах входа: права вернулись, закрытый канал снова виден.
    enable_totp(conn, ctx.user, "пароль-лисы")
    {_fox, %{channel: %{channel_id: ^secret}}} = event(fox, :channel_created)

    assert %{allowed: true, source: :PERMISSION_SOURCE_ADMINISTRATOR} =
             verdict(conn, ctx, :PERMISSION_KICK_MEMBERS)
  end
end
