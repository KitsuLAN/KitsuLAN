defmodule KitsulanWeb.NumberRangeTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Message.V1, as: M
  alias KitsulanWeb.NumberRange

  @max (1 <<< 63) - 1
  @big 1 <<< 63

  test "предел 2^63−1 — в пределах, 2^63 — нет" do
    assert NumberRange.check(%M.GetHistoryRequest{guild_id: @max, channel_id: @max}) == :ok
    assert NumberRange.check(%M.GetHistoryRequest{guild_id: @big}) == {:error, "guild_id"}
  end

  test "uint64, поле oneof и повторяющееся поле" do
    assert NumberRange.check(%M.GetChannelChangesRequest{since_pts: @big}) ==
             {:error, "since_pts"}

    assert NumberRange.check(%M.GetHistoryRequest{anchor: {:around_id, @big}}) ==
             {:error, "around_id"}

    assert NumberRange.check(%GW.RequestMembers{user_ids: [1, @big]}) == {:error, "user_ids"}
  end

  test "вложенное сообщение — путь через точку" do
    request = %G.ReplacePermissionOverwritesRequest{
      overwrites: [%G.PermissionOverwrite{target_id: 1}, %G.PermissionOverwrite{target_id: @big}]
    }

    assert NumberRange.check(request) == {:error, "overwrites.target_id"}
  end

  test "наборы битов — во всём диапазоне" do
    all = (1 <<< 64) - 1

    assert NumberRange.check(%M.SendMessageRequest{nonce: all}) == :ok
    assert NumberRange.check(%GW.RequestMembers{nonce: all}) == :ok

    request = %G.ReplacePermissionOverwritesRequest{
      overwrites: [%G.PermissionOverwrite{target_id: 1, allow: all, deny: all}]
    }

    assert NumberRange.check(request) == :ok
  end
end
