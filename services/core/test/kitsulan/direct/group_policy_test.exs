defmodule Kitsulan.Direct.GroupPolicyTest do
  use ExUnit.Case, async: true
  alias Kitsulan.Direct.GroupPolicy

  test "лимит включает владельца, нельзя войти самостоятельно или повторить участника" do
    limit = Kitsulan.Instance.group_dm_limit()
    assert {:error, :limit} = GroupPolicy.create(1, Enum.to_list(2..(limit + 1)))
    assert {:error, :invalid_members} = GroupPolicy.create(1, [2])
    assert {:error, :invalid_members} = GroupPolicy.create(1, [2, 2])
    assert {:error, :invalid_members} = GroupPolicy.add(1, [1, 2], [2])
    assert {:error, :denied} = GroupPolicy.add(3, [1, 2], [3])
  end

  test "граница истории фиксируется для каждого вступления" do
    assert GroupPolicy.history_floor(GroupPolicy.default_history(), 100) == 100
    assert GroupPolicy.history_floor(:all, 150) == 0
    assert GroupPolicy.history_floor(:since_join, 200) == 200
  end

  test "владелец по давности текущего участия" do
    a = %{user_id: 7, join_id: 100}
    b = %{user_id: 2, join_id: 101}
    assert GroupPolicy.successor([b, a]) == 7
    assert GroupPolicy.successor([%{a | join_id: 102}, b]) == 2
    assert GroupPolicy.successor([b]) == 2
    assert GroupPolicy.successor([]) == nil
  end
end
