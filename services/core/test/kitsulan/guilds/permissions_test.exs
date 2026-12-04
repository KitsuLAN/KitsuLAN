defmodule Kitsulan.Guilds.PermissionsTest do
  use ExUnit.Case, async: true

  alias Kitsulan.Guilds.{Channel, Guild, Member, Overwrite, Permissions, Role, State}

  @guild 100
  @owner 1
  @mod 2
  @user 3
  @mod_role 10
  @admin_role 11
  @category 20
  @inside 21
  @own 22

  # Гильдия: владелец, модератор (manage_channels + kick), обычный участник.
  # Категория закрыта для @everyone; @inside — без своих переопределений,
  # @own — со своими (открыт).
  defp state(extra_roles \\ []) do
    roles =
      [
        %Role{
          id: @guild,
          guild_id: @guild,
          position: 0,
          permissions: Permissions.default_everyone()
        },
        %Role{
          id: @mod_role,
          guild_id: @guild,
          position: 1,
          permissions: Permissions.mask([:manage_channels, :kick_members])
        },
        %Role{
          id: @admin_role,
          guild_id: @guild,
          position: 2,
          permissions: Permissions.mask([:administrator])
        }
      ] ++ extra_roles

    deny_view = %Overwrite{
      target: :role,
      target_id: @guild,
      deny: Permissions.mask([:view_channel])
    }

    allow_view = %Overwrite{
      target: :role,
      target_id: @guild,
      allow: Permissions.mask([:view_channel])
    }

    %State{
      guild: %Guild{id: @guild, owner_id: @owner},
      roles: Map.new(roles, &{&1.id, &1}),
      channels: %{
        @category => %Channel{id: @category, kind: :category, overwrites: [deny_view]},
        @inside => %Channel{id: @inside, kind: :text, parent_id: @category, overwrites: []},
        @own => %Channel{id: @own, kind: :text, parent_id: @category, overwrites: [allow_view]}
      },
      members: %{
        @owner => %Member{user_id: @owner, role_ids: []},
        @mod => %Member{user_id: @mod, role_ids: [@mod_role]},
        @user => %Member{user_id: @user, role_ids: []}
      }
    }
  end

  test "база: @everyone и роли участника" do
    s = state()
    assert Permissions.has?(Permissions.in_guild(s, @user), :send_messages)
    refute Permissions.has?(Permissions.in_guild(s, @user), :manage_channels)
    assert Permissions.has?(Permissions.in_guild(s, @mod), :manage_channels)
    assert Permissions.in_guild(s, 999) == 0
  end

  test "владелец и administrator — все права, мимо переопределений" do
    s = put_in(state().members[@user].role_ids, [@admin_role])
    assert Permissions.in_guild(s, @owner) == Permissions.all()
    assert Permissions.in_channel(s, @owner, @inside) == Permissions.all()
    assert Permissions.in_channel(s, @user, @inside) == Permissions.all()
  end

  test "канал без своих переопределений наследует категорию (Р34)" do
    s = state()
    assert Permissions.in_channel(s, @user, @category) == 0
    assert Permissions.in_channel(s, @user, @inside) == 0
  end

  test "свои переопределения канала заменяют категорийные" do
    assert Permissions.has?(Permissions.in_channel(state(), @user, @own), :send_messages)
  end

  test "порядок: запрет @everyone, разрешение роли, запрет участнику" do
    role_allow = %Overwrite{
      target: :role,
      target_id: @mod_role,
      allow: Permissions.mask([:view_channel])
    }

    member_deny = %Overwrite{
      target: :member,
      target_id: @mod,
      deny: Permissions.mask([:send_messages])
    }

    s =
      update_in(state().channels[@category].overwrites, &(&1 ++ [role_allow, member_deny]))

    mask = Permissions.in_channel(s, @mod, @inside)
    assert Permissions.has?(mask, :view_channel)
    refute Permissions.has?(mask, :send_messages)
    assert Permissions.in_channel(s, @user, @inside) == 0
  end

  test "иерархия: ранг по высшей роли, владелец выше всех" do
    s = state()
    assert Permissions.rank(s, @user) == 0
    assert Permissions.rank(s, @mod) == 1
    assert Permissions.outranks?(s, @mod, @user)
    refute Permissions.outranks?(s, @user, @mod)
    assert Permissions.outranks?(s, @owner, @mod)
    assert Permissions.above_role?(s, @mod, 0)
    refute Permissions.above_role?(s, @mod, 1)
  end

  describe "правило новых прав (Р361)" do
    test "каждое право контракта — в ядре, у каждого записано, как его вводили" do
      contract =
        for {name, bit} <- Kitsulan.Guild.V1.Permission.mapping(), bit > 0, into: %{} do
          {name
           |> Atom.to_string()
           |> String.replace_prefix("PERMISSION_", "")
           |> String.downcase()
           |> String.to_atom(), bit}
        end

      assert Permissions.bits() == contract
      assert Enum.sort(Map.keys(Permissions.introduced())) == Enum.sort(Map.keys(contract))
    end

    test "новая возможность — не у @everyone новой гильдии; засеянное — у неё" do
      everyone = Permissions.default_everyone()

      for {name, how} <- Permissions.introduced() do
        case how do
          {:admin, _decision} ->
            refute Permissions.has?(everyone, name), "#{name}: новая возможность у @everyone"

          {:seeded, from, _decision} ->
            assert from == :everyone or Map.has_key?(Permissions.bits(), from)
            assert Permissions.has?(everyone, name), "#{name}: засеянное не у @everyone"

          :initial ->
            :ok
        end
      end
    end
  end
end
