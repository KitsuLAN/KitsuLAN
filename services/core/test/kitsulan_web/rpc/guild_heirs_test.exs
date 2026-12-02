defmodule KitsulanWeb.Rpc.GuildHeirsTest do
  @moduledoc """
  Наследники сообщества (Р288): очередь и её правила, отказ, уход из сообщества; передача владения
  при удалении учётной записи, за отсутствие и за отключение владельца.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.{Guild, Heirs}
  alias Kitsulan.Identity.{Deletion, User}
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Repo

  @guilds "kitsulan.guild.v1.GuildService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp set_heirs(conn, ctx, token, heir_ids, days \\ 90) do
    request = %G.SetGuildHeirsRequest{
      guild_id: ctx.guild_id,
      heir_ids: heir_ids,
      inherit_after_days: days
    }

    call(conn, @guilds, "SetGuildHeirs", request, token: token)
  end

  defp guild(ctx), do: Repo.get(Guild, ctx.guild_id)

  defp violation(result) do
    assert {:error, "invalid_argument", %{field_violations: [%{field: field}]}, _} = result
    field
  end

  defp shift(user_id, field, days) do
    at = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)
    Repo.update_all(from(u in User, where: u.id == ^user_id), set: [{field, at}])
  end

  test "очередь: только владелец, участники, до трёх, срок 0/30/90/180", %{conn: conn} = ctx do
    assert {:error, "permission_denied", _, _} = set_heirs(conn, ctx, ctx.user, [ctx.user_id])
    assert violation(set_heirs(conn, ctx, ctx.owner, [ctx.user_id], 45)) == "inherit_after_days"
    assert violation(set_heirs(conn, ctx, ctx.owner, [ctx.owner_id])) == "heir_ids"
    assert violation(set_heirs(conn, ctx, ctx.owner, [424_242])) == "heir_ids"
    assert violation(set_heirs(conn, ctx, ctx.owner, [ctx.user_id, ctx.user_id])) == "heir_ids"

    {:ok, %{guild: g}} = set_heirs(conn, ctx, ctx.owner, [ctx.user_id], 30)
    assert {g.heir_ids, g.inherit_after_days} == {[ctx.user_id], 30}

    # Наследник отказывается — очередь пуста.
    {:ok, _} =
      call(conn, @guilds, "DeclineGuildHeir", %G.DeclineGuildHeirRequest{guild_id: ctx.guild_id},
        token: ctx.user
      )

    assert guild(ctx).heir_ids == []

    # Ушедший из сообщества уходит и из очереди.
    {:ok, _} = set_heirs(conn, ctx, ctx.owner, [ctx.user_id])

    {:ok, _} =
      call(conn, @guilds, "LeaveGuild", %G.LeaveGuildRequest{guild_id: ctx.guild_id},
        token: ctx.user
      )

    assert guild(ctx).heir_ids == []
  end

  test "удаление учётной записи владельца: с наследником можно, к сроку сообщество — ему",
       %{conn: conn} = ctx do
    {:ok, _} = Kitsulan.Admin.set_admin(:cli, ctx.user_id, true)

    delete = %Id.DeleteAccountRequest{confirmation: {:password, "пароль-владельца"}}

    assert {:error, "failed_precondition", _, _} =
             call(conn, "kitsulan.identity.v1.IdentityService", "DeleteAccount", delete,
               token: ctx.owner
             )

    {:ok, _} = set_heirs(conn, ctx, ctx.owner, [ctx.user_id])

    {:ok, _} =
      call(conn, "kitsulan.identity.v1.IdentityService", "DeleteAccount", delete,
        token: ctx.owner
      )

    shift(ctx.owner_id, :deletion_at, 0)
    assert Deletion.finalize_due() == 1
    assert {guild(ctx).owner_id, guild(ctx).heir_ids} == {ctx.user_id, []}
    assert Repo.get(User, ctx.owner_id).deleted_at != nil
  end

  test "отсутствие владельца дольше срока и отключение дольше 7 дней", %{conn: conn} = ctx do
    {:ok, _} = set_heirs(conn, ctx, ctx.owner, [ctx.user_id], 30)

    # Не был 29 дней — рано.
    shift(ctx.owner_id, :last_active_at, 29)
    assert Heirs.sweep() == 0
    assert guild(ctx).owner_id == ctx.owner_id

    shift(ctx.owner_id, :last_active_at, 31)
    assert Heirs.sweep() == 1
    assert guild(ctx).owner_id == ctx.user_id

    # Обратно владельцу — и отключение: «не передавать за отсутствие», отключён 3 дня — рано, 8 — пора.
    back = %G.TransferOwnershipRequest{
      guild_id: ctx.guild_id,
      user_id: ctx.owner_id,
      password: "пароль-лисы"
    }

    {:ok, _} = call(conn, @guilds, "TransferOwnership", back, token: ctx.user)
    {:ok, _} = set_heirs(conn, ctx, ctx.owner, [ctx.user_id], 0)
    shift(ctx.owner_id, :last_active_at, 400)
    shift(ctx.owner_id, :deactivated_at, 3)
    assert Heirs.sweep() == 0
    shift(ctx.owner_id, :deactivated_at, 8)
    assert Heirs.sweep() == 1
    assert guild(ctx).owner_id == ctx.user_id

    # Повод — кодом, не текстом на языке сервера (Р328).
    assert ["owner_inactive", "owner_deactivated"] ==
             Repo.all(
               from a in "audit_log",
                 where: a.scope_id == ^ctx.guild_id and a.kind == "guild.ownership_inherited",
                 order_by: a.id,
                 select: a.reason
             )
  end
end
