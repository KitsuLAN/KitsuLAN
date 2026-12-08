defmodule KitsulanWeb.Gateway.PassiveTest do
  @moduledoc "Р367, шаг 3: решения пассивного режима — целиком или головой канала (Р373 — уровни)."
  use ExUnit.Case, async: true

  alias Kitsulan.Messages.Message
  alias Kitsulan.Settings.NotificationSetting
  alias KitsulanWeb.Gateway.Passive

  @guild 1
  @category 10
  @channel 11
  @other 12
  @thread 13
  @me 100

  defp passive(levels \\ [], default \\ :inherit) do
    snapshot = %{
      guild: %{id: @guild, default_notification_level: default},
      channels: [
        %{id: @category, parent_id: nil},
        %{id: @channel, parent_id: @category},
        %{id: @other, parent_id: nil}
      ],
      threads: [%{thread: %{id: @thread, parent_id: @channel}}]
    }

    settings =
      for {channel_id, level} <- levels,
          do: %NotificationSetting{guild_id: @guild, channel_id: channel_id, level: level}

    true |> Passive.new(settings) |> Passive.snapshot(snapshot)
  end

  defp created(channel_id, fields \\ []),
    do: {:message_created, struct!(%Message{channel_id: channel_id}, fields), 1, %{}}

  test "обычный режим — всё целиком" do
    off = Passive.new(false, [])
    assert Passive.classify(off, @guild, created(@channel), @me) == :full
    assert Passive.typing?(off, @channel) and Passive.counts?(off, @guild)
    assert Passive.voice?(off, @guild, MapSet.new())
  end

  test "фокус — целиком; вне фокуса — голова канала, не о сообщениях — целиком" do
    p = Passive.focus(passive(), true, @guild, [@channel, 2, 3, 4, @other])

    assert Passive.classify(p, @guild, created(@channel), @me) == :full
    # Пятый канал фокуса сервер не смотрит.
    assert Passive.classify(p, @guild, created(@other), @me) == {:head, @other}

    for event <- [
          {:messages_deleted, @other, [5], 2},
          {:reaction_updated, %{channel_id: @other}},
          {:reactions_cleared, %{channel_id: @other}},
          {:pin_updated, %{channel_id: @other}},
          {:message_updated, %Message{channel_id: @other}, 3, %{}}
        ],
        do: assert(Passive.classify(p, @guild, event, @me) == {:head, @other})

    assert Passive.classify(p, @guild, {:member_removed, 7}, @me) == :full
    assert Passive.classify(p, @guild, {:channel_deleted, @other}, @me) == :full
  end

  test "упоминание получателя, любой роли и @everyone — целиком" do
    p = passive()
    assert Passive.classify(p, @guild, created(@other, mention_user_ids: [@me]), @me) == :full
    assert Passive.classify(p, @guild, created(@other, mention_role_ids: [55]), @me) == :full
    assert Passive.classify(p, @guild, created(@other, mention_everyone: true), @me) == :full

    assert Passive.classify(p, @guild, created(@other, mention_user_ids: [7]), @me) ==
             {:head, @other}
  end

  test "«все сообщения» — только выбранные явно: первый явный уровень по цепочке (Р373)" do
    # Умолчание «наследовать» — как «только упоминания».
    refute Passive.all_messages?(passive(), @guild, @channel)
    # Администратор явно поставил «все сообщения».
    assert Passive.all_messages?(passive([], :all), @guild, @channel)
    # Свой выбор для сообщества сильнее умолчания.
    refute Passive.all_messages?(passive([{nil, :mentions}], :all), @guild, @channel)
    assert Passive.all_messages?(passive([{nil, :all}]), @guild, @other)

    # Канал сильнее сообщества; категория — для своих каналов и их веток.
    assert Passive.all_messages?(passive([{@channel, :all}, {nil, :none}]), @guild, @channel)
    assert Passive.all_messages?(passive([{@category, :all}]), @guild, @thread)
    refute Passive.all_messages?(passive([{@category, :all}]), @guild, @other)
    # «Наследовать» у канала — дальше по цепочке.
    refute Passive.all_messages?(
             passive([{@channel, :inherit}, {@category, :mentions}], :all),
             @guild,
             @channel
           )

    p = passive([{@channel, :all}])
    assert Passive.classify(p, @guild, created(@thread), @me) == :full
    assert Passive.classify(p, @guild, {:reaction_updated, %{channel_id: @channel}}, @me) == :full
  end

  test "настройки и события сообщества меняют решения" do
    p =
      passive()
      |> Passive.setting(%NotificationSetting{guild_id: @guild, channel_id: @other, level: :all})

    assert Passive.all_messages?(p, @guild, @other)

    # Канал переехал в категорию с «все сообщения».
    p = passive([{@category, :all}])
    refute Passive.all_messages?(p, @guild, @other)
    p = Passive.learn(p, @guild, {:channel_updated, %{id: @other, parent_id: @category}})
    assert Passive.all_messages?(p, @guild, @other)

    p = Passive.learn(passive(), @guild, {:guild_updated, %{default_notification_level: :all}})
    assert Passive.all_messages?(p, @guild, @other)
    refute Passive.all_messages?(Passive.forget(p, @guild), @guild, @other)

    # Настройка личного канала (без сообщества) решений не трогает.
    assert Passive.setting(passive(), %NotificationSetting{
             guild_id: nil,
             channel_id: 5,
             level: :all
           }) == passive()
  end

  test "«печатает…» — фокус; счётчики — открытое сообщество; голос — ещё и где ты сам" do
    p = Passive.focus(passive(), true, @guild, [@channel])
    assert Passive.typing?(p, @channel)
    refute Passive.typing?(p, @other)
    assert Passive.counts?(p, @guild)
    refute Passive.counts?(p, 2)
    assert Passive.voice?(p, @guild, MapSet.new())
    assert Passive.voice?(p, 2, MapSet.new([2]))
    refute Passive.voice?(p, 3, MapSet.new([2]))
  end
end
