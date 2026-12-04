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

  describe "почему есть или нет права (Р361)" do
    defp verdict(verdicts, name), do: Enum.find(verdicts, &(&1.permission == name))

    test "в сообществе: роль, давшая право, или ни одной" do
      verdicts = Permissions.explain(state(), @mod, nil)

      assert Enum.map(verdicts, & &1.permission) ==
               Enum.sort_by(Map.keys(Permissions.bits()), &Permissions.bits()[&1])

      assert %{allowed: true, source: :role, source_id: @mod_role} =
               verdict(verdicts, :manage_channels)

      assert %{allowed: true, source: :role, source_id: @guild} =
               verdict(verdicts, :send_messages)

      assert %{allowed: false, source: :no_role, source_id: 0} = verdict(verdicts, :ban_members)
      assert Permissions.explain(state(), 999, nil) == nil
      assert Permissions.explain(state(), @mod, 404) == nil
    end

    test "владелец и администратор — всё, переопределения не действуют" do
      for verdict <- Permissions.explain(state(), @owner, @inside) do
        assert %{allowed: true, source: :owner} = verdict
      end

      s = put_in(state().members[@user].role_ids, [@admin_role])

      for verdict <- Permissions.explain(s, @user, @inside) do
        assert %{allowed: true, source: :administrator, source_id: @admin_role} = verdict
      end
    end

    test "канал: переопределение категории, без «Видеть канал» остальное снято" do
      verdicts = Permissions.explain(state(), @user, @inside)

      assert %{allowed: false, source: :channel_everyone, source_channel_id: @category} =
               verdict(verdicts, :view_channel)

      assert %{allowed: false, source: :no_view} = verdict(verdicts, :send_messages)

      verdicts = Permissions.explain(state(), @user, @own)

      assert %{allowed: true, source: :channel_everyone, source_channel_id: @own} =
               verdict(verdicts, :view_channel)

      assert %{allowed: true, source: :role, source_id: @guild} =
               verdict(verdicts, :send_messages)
    end

    test "порядок: участник сильнее ролей, разрешение роли сильнее её запрета и @everyone" do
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

      s = update_in(state().channels[@category].overwrites, &(&1 ++ [role_allow, member_deny]))
      verdicts = Permissions.explain(s, @mod, @inside)

      assert %{
               allowed: true,
               source: :channel_role,
               source_id: @mod_role,
               source_channel_id: @category
             } =
               verdict(verdicts, :view_channel)

      assert %{allowed: false, source: :channel_member, source_channel_id: @category} =
               verdict(verdicts, :send_messages)
    end

    # Ответ — от самой проверки; источник обязан его объяснять. Случайные роли и переопределения.
    test "источник объясняет ответ проверки — на случайных правах" do
      :rand.seed(:exsss, {361, 4, 12})
      names = Map.keys(Permissions.bits()) -- [:administrator]
      some = fn -> Permissions.mask(Enum.take_random(names, :rand.uniform(6))) end
      maybe = fn -> if :rand.uniform(2) == 1, do: some.(), else: 0 end

      for _round <- 1..200 do
        extra = %Role{id: 12, guild_id: @guild, position: 3, permissions: some.()}

        overwrites =
          for {target, id} <- [role: @guild, role: @mod_role, role: 12, member: @mod],
              :rand.uniform(3) > 1,
              do: %Overwrite{target: target, target_id: id, allow: maybe.(), deny: maybe.()}

        s =
          state([extra])
          |> put_in([Access.key(:roles), @guild, Access.key(:permissions)], some.())
          |> put_in([Access.key(:members), @mod, Access.key(:role_ids)], [@mod_role, 12])
          |> put_in([Access.key(:channels), @own, Access.key(:overwrites)], overwrites)

        for channel <- [nil, @own, @inside], v <- Permissions.explain(s, @mod, channel) do
          mask =
            if channel,
              do: Permissions.in_channel(s, @mod, channel),
              else: Permissions.in_guild(s, @mod)

          assert v.allowed == Permissions.has?(mask, v.permission)
          assert explains?(s, channel, v), inspect({channel, v})
        end
      end
    end

    defp explains?(s, channel, %{permission: name, allowed: allowed} = v) do
      ow = fn target, id ->
        Enum.find(
          s.channels[v.source_channel_id].overwrites,
          &(&1.target == target and &1.target_id == id)
        )
      end

      case v.source do
        :role ->
          allowed and Permissions.has?(s.roles[v.source_id].permissions, name)

        :no_role ->
          not allowed

        :no_view ->
          channel != nil and not allowed

        :channel_everyone ->
          Permissions.has?(ow.(:role, @guild).allow, name) == allowed

        :channel_member ->
          Permissions.has?(ow.(:member, @mod).allow, name) == allowed

        :channel_role ->
          o = ow.(:role, v.source_id)
          if allowed, do: Permissions.has?(o.allow, name), else: Permissions.has?(o.deny, name)
      end
    end
  end

  describe "тайм-аут (паритет 2.2)" do
    test "снимает права общаться, не трогая видимость; владельца и администратора не касается" do
      later = System.os_time(:millisecond) + 60_000
      s = put_in(state().members[@mod].timeout_until_ms, later)

      for mask <- [Permissions.in_guild(s, @mod), Permissions.in_channel(s, @mod, @own)] do
        assert Permissions.has?(mask, :view_channel) and Permissions.has?(mask, :read_history)
        assert Permissions.has?(mask, :manage_channels)
        for name <- Permissions.timeout_masked(), do: refute(Permissions.has?(mask, name))
      end

      assert Permissions.timed_out?(s, @mod)

      s = put_in(s.members[@owner].timeout_until_ms, later)
      refute Permissions.timed_out?(s, @owner)
      assert Permissions.in_guild(s, @owner) == Permissions.all()

      s =
        put_in(s.members[@user], %{
          s.members[@user]
          | role_ids: [@admin_role],
            timeout_until_ms: later
        })

      assert Permissions.in_guild(s, @user) == Permissions.all()

      expired = put_in(state().members[@mod].timeout_until_ms, System.os_time(:millisecond) - 1)
      assert Permissions.has?(Permissions.in_guild(expired, @mod), :send_messages)
    end
  end
end
