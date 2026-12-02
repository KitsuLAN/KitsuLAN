defmodule KitsulanWeb.Rpc.OverwriteCascadeTest do
  @moduledoc "Р311: переопределения прав ссылаются на роль внешним ключом — удаление роли уносит их."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.{Guilds, Repo}

  @guilds "kitsulan.guild.v1.GuildService"

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp overwrite_rows(role_id) do
    Repo.all(
      from o in "permission_overwrites", where: o.role_id == ^role_id, select: o.channel_id
    )
  end

  test "deleting a role removes its overwrites from the database and the guild state",
       %{conn: conn} = ctx do
    {:ok, %{role: role}} =
      call(
        conn,
        @guilds,
        "CreateRole",
        %G.CreateRoleRequest{guild_id: ctx.guild_id, name: "Лисы"},
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @guilds,
        "SetPermissionOverwrite",
        %G.SetPermissionOverwriteRequest{
          guild_id: ctx.guild_id,
          channel_id: ctx.public,
          overwrite: %G.PermissionOverwrite{
            target: :OVERWRITE_TARGET_ROLE,
            target_id: role.role_id,
            allow: 1
          }
        },
        token: ctx.owner
      )

    assert overwrite_rows(role.role_id) == [ctx.public]

    {:ok, _} =
      call(
        conn,
        @guilds,
        "DeleteRole",
        %G.DeleteRoleRequest{
          guild_id: ctx.guild_id,
          role_id: role.role_id
        },
        token: ctx.owner
      )

    assert overwrite_rows(role.role_id) == []
    {:ok, state} = Guilds.state(ctx.guild_id)
    refute Enum.any?(state.channels[ctx.public].overwrites, &(&1.target_id == role.role_id))
  end
end
