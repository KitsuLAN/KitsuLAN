defmodule Kitsulan.Guilds.MediaFilterTest do
  use ExUnit.Case, async: true
  alias Kitsulan.Guilds.MediaFilter

  @channel %{nsfw: false}
  @guild %{nsfw: false, explicit_content_filter: 0}

  test "публикация усиливает любой режим только вне контекста 18+" do
    for {value, mode} <- [{0, :disabled}, {1, :without_roles}, {2, :everyone}] do
      guild = %{@guild | explicit_content_filter: value}
      assert MediaFilter.mode(guild, @channel, true) == :everyone
      assert MediaFilter.mode(guild, @channel, false) == mode

      for published <- [true, false] do
        assert MediaFilter.mode(guild, %{nsfw: true}, published) == :disabled
        assert MediaFilter.mode(%{guild | nsfw: true}, @channel, published) == :disabled
      end
    end
  end

  test "исключение по роли требует назначения и действует только в режиме без ролей" do
    for member <- [nil, %{role_ids: []}, %{role_ids: [42]}] do
      assert MediaFilter.required?(:everyone, member)
      refute MediaFilter.required?(:disabled, member)
      assert MediaFilter.required?(:without_roles, member) == (member != %{role_ids: [42]})
    end
  end

  test "сбой не считается ни чистым результатом, ни срабатыванием" do
    assert MediaFilter.outcome({:ok, :clear}) == :clear
    assert MediaFilter.outcome({:ok, :sensitive}) == :sensitive

    for result <- [nil, {:ok, nil}, {:error, :timeout}, {:error, :overloaded}, {:error, :decode}] do
      assert MediaFilter.outcome(result) == :unverified
    end
  end
end
