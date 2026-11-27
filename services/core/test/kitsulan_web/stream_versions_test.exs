defmodule KitsulanWeb.StreamVersionsTest do
  @moduledoc "Ш5.3б: версии потоков аккаунта (Р87) и структуры сообщества (Р86)."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.{Account, Repo}
  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Guilds.{Guild, Member}
  alias Kitsulan.Relationship.V1, as: R

  @guilds "kitsulan.guild.v1.GuildService"
  @relationships "kitsulan.relationship.v1.RelationshipService"

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp guild_version(guild_id),
    do: Repo.one!(from g in Guild, where: g.id == ^guild_id, select: g.version)

  defp block(conn, token, user_id, issued_at_ms) do
    request = %R.SetBlockedRequest{user_id: user_id, blocked: true, issued_at_ms: issued_at_ms}
    call(conn, @relationships, "SetBlocked", request, token: token)
  end

  test "структура: версия растёт с изменением и приходит следом за событием",
       %{conn: conn, port: port} = ctx do
    {owner, _, _} = identify(port, ctx.owner)
    before = guild_version(ctx.guild_id)

    create = %G.CreateChannelRequest{
      guild_id: ctx.guild_id,
      kind: :CHANNEL_KIND_TEXT,
      name: "новости"
    }

    {:ok, _} = call(conn, @guilds, "CreateChannel", create, token: ctx.owner)

    assert guild_version(ctx.guild_id) == before + 1

    {owner, %GW.ServerFrame{kind: {:event, %{kind: {:channel_created, _}}}}} = next_event(owner)
    {_owner, %GW.ServerFrame{kind: {:event, %{kind: {:stream_version, v}}}}} = next_event(owner)
    assert {v.kind, v.id, v.version} == {:STREAM_KIND_GUILD, ctx.guild_id, before + 1}

    # Отказ (нет права) версию не двигает.
    assert {:error, _, _, _} = call(conn, @guilds, "CreateChannel", create, token: ctx.user)
    assert guild_version(ctx.guild_id) == before + 1
  end

  test "аккаунт: версии подряд, строка несёт свою, неприменённое не тратит номер",
       %{conn: conn, port: port} = ctx do
    {user, _, _} = identify(port, ctx.user)
    start = Account.version(ctx.user_id)
    at = System.os_time(:millisecond)

    {:ok, %{applied: true}} = block(conn, ctx.user, ctx.owner_id, at)
    assert Account.version(ctx.user_id) == start + 1

    {user, %GW.ServerFrame{kind: {:event, %{kind: {:block_updated, _}}}}} = next_event(user)
    {_user, %GW.ServerFrame{kind: {:event, %{kind: {:stream_version, v}}}}} = next_event(user)
    assert {v.kind, v.id, v.version} == {:STREAM_KIND_ACCOUNT, ctx.user_id, start + 1}

    # Запоздавшее офлайн-действие не применяется — и номер не тратится.
    {:ok, %{applied: false}} = block(conn, ctx.user, ctx.owner_id, at - 10_000)
    assert Account.version(ctx.user_id) == start + 1
  end

  test "своё участие — строка потока аккаунта вступившего", ctx do
    member = Repo.get_by!(Member, guild_id: ctx.guild_id, user_id: ctx.user_id)
    assert member.version > 0 and member.version <= Account.version(ctx.user_id)
  end
end
