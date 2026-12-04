defmodule KitsulanWeb.ExplainPermissionsTest do
  @moduledoc """
  «Почему нет права» (Р361): `GuildService.ExplainPermissions` — свои права каждому, чужие — с «Управлять
  ролями»; канал — видимый спрашивающему, ветка — не канал.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Thread.V1, as: T

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp explain(conn, token, ctx, fields) do
    request = struct(%G.ExplainPermissionsRequest{guild_id: ctx.guild_id}, fields)
    call(conn, @guilds, "ExplainPermissions", request, token: token)
  end

  defp verdict(permissions, name), do: Enum.find(permissions, &(&1.permission == name))

  test "свои права: каждому, в видимом канале", %{conn: conn} = ctx do
    assert {:ok, %{permissions: permissions}} =
             explain(conn, ctx.user, ctx, channel_id: ctx.public)

    assert length(permissions) == map_size(Kitsulan.Guilds.Permissions.bits())

    assert %{allowed: true, source: :PERMISSION_SOURCE_ROLE, source_id: id} =
             verdict(permissions, :PERMISSION_SEND_MESSAGES)

    assert id == ctx.guild_id

    assert %{allowed: false, source: :PERMISSION_SOURCE_NO_ROLE} =
             verdict(permissions, :PERMISSION_BAN_MEMBERS)

    assert {:error, "not_found", _, _} = explain(conn, ctx.user, ctx, channel_id: ctx.secret)

    assert {:ok, %{permissions: permissions}} = explain(conn, ctx.owner, ctx, [])
    assert Enum.all?(permissions, &(&1.allowed and &1.source == :PERMISSION_SOURCE_OWNER))
  end

  test "чужие права — с «Управлять ролями»: почему не видит канал", %{conn: conn} = ctx do
    assert {:error, "permission_denied", _, _} =
             explain(conn, ctx.user, ctx, user_id: ctx.owner_id)

    assert {:ok, %{permissions: permissions}} =
             explain(conn, ctx.owner, ctx, channel_id: ctx.secret, user_id: ctx.user_id)

    assert %{allowed: false, source: :PERMISSION_SOURCE_CHANNEL_EVERYONE, source_channel_id: id} =
             verdict(permissions, :PERMISSION_VIEW_CHANNEL)

    assert id == ctx.secret

    assert %{allowed: false, source: :PERMISSION_SOURCE_NO_VIEW} =
             verdict(permissions, :PERMISSION_SEND_MESSAGES)

    assert {:error, "not_found", _, _} = explain(conn, ctx.owner, ctx, user_id: 404)
  end

  test "ветка — не канал", %{conn: conn} = ctx do
    {:ok, %{thread: thread}} =
      call(
        conn,
        "kitsulan.thread.v1.ThreadService",
        "CreateThread",
        %T.CreateThreadRequest{channel_id: ctx.public, name: "ветка"},
        token: ctx.owner
      )

    assert {:error, "not_found", _, _} =
             explain(conn, ctx.owner, ctx, channel_id: thread.thread_id)
  end
end
