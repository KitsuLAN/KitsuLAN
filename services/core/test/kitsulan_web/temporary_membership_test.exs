defmodule KitsulanWeb.TemporaryMembershipTest do
  @moduledoc """
  Временное членство по инвайту (паритет 2.2, Р362): вступить — только с подключённой сессией; сессий не
  осталось — участие удаляется; роль делает его постоянным.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.{Expiry, Member}
  alias Kitsulan.Repo
  alias KitsulanWeb.GatewayClient, as: Client

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Пользователь из мира — не участник, временный инвайт на руках.
  setup %{conn: conn} = ctx do
    {:ok, _} =
      call(conn, @guilds, "LeaveGuild", %G.LeaveGuildRequest{guild_id: ctx.guild_id},
        token: ctx.user
      )

    {:ok, %{invite: invite}} =
      call(
        conn,
        @guilds,
        "CreateInvite",
        %G.CreateInviteRequest{guild_id: ctx.guild_id, temporary: true},
        token: ctx.owner
      )

    assert invite.temporary
    {:ok, code: invite.code}
  end

  defp join(conn, ctx),
    do:
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: ctx.code}, token: ctx.user)

  defp member(ctx), do: Repo.get_by(Member, guild_id: ctx.guild_id, user_id: ctx.user_id)

  defp eventually(fun, tries \\ 50) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && eventually(fun, tries - 1)
    end
  end

  test "вступить — только на связи; ушёл из сети — участия нет",
       %{conn: conn, port: port} = ctx do
    assert {:error, "failed_precondition",
            %{reason: :ERROR_REASON_TEMPORARY_INVITE_REQUIRES_PRESENCE}, _} = join(conn, ctx)

    {client, _synced, _} = sync(port, ctx.user)
    assert {:ok, _} = join(conn, ctx)
    assert member(ctx).temporary
    search = %G.SearchMembersRequest{guild_id: ctx.guild_id, invite_codes: [ctx.code]}

    assert {:ok, %{join_info: [source]}} =
             call(conn, @guilds, "SearchMembers", search, token: ctx.owner)

    assert {source.source, source.inviter_id} == {:MEMBER_JOIN_SOURCE_INVITE, ctx.owner_id}

    Client.close(client)
    assert eventually(fn -> member(ctx) == nil end)
    {:ok, state} = Kitsulan.Guilds.state(ctx.guild_id)
    refute Map.has_key?(state.members, ctx.user_id)
  end

  test "роль делает участие постоянным; наследником временный не становится",
       %{conn: conn, port: port} = ctx do
    {client, _synced, _} = sync(port, ctx.user)
    {:ok, _} = join(conn, ctx)

    heirs = %G.SetGuildHeirsRequest{
      guild_id: ctx.guild_id,
      heir_ids: [ctx.user_id],
      inherit_after_days: 30
    }

    assert {:error, "invalid_argument", _, _} =
             call(conn, @guilds, "SetGuildHeirs", heirs, token: ctx.owner)

    create = %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "Гость"}
    {:ok, %{role: role}} = call(conn, @guilds, "CreateRole", create, token: ctx.owner)

    grant = %G.UpdateMemberRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.user_id,
      replace_roles: true,
      role_ids: [role.role_id]
    }

    {:ok, _} = call(conn, @guilds, "UpdateMember", grant, token: ctx.owner)
    refute member(ctx).temporary

    Client.close(client)
    Process.sleep(200)
    assert member(ctx)
  end

  test "запасной путь: проход убирает временного без сессии", %{conn: conn, port: port} = ctx do
    {client, _synced, _} = sync(port, ctx.user)
    {:ok, _} = join(conn, ctx)

    # Процесс сообщества не узнал об уходе (спал, узел упал): только проход.
    [{pid, _}] = Registry.lookup(Kitsulan.Guilds.Registry, ctx.guild_id)
    :ok = DynamicSupervisor.terminate_child(Kitsulan.Guilds.Supervisor, pid)
    Client.close(client)
    assert eventually(fn -> not Kitsulan.Presence.connected?(ctx.user_id) end)

    # Вступил только что — проход ждёт: успеть подключиться после регистрации.
    assert Expiry.sweep() == 0
    assert member(ctx)

    Repo.update_all(from(m in Member, where: m.user_id == ^ctx.user_id),
      set: [joined_at: DateTime.add(DateTime.utc_now(), -300, :second)]
    )

    assert Expiry.sweep() == 1
    refute member(ctx)
  end
end
