defmodule Kitsulan.Guilds.Snapshot do
  @moduledoc """
  Гильдия глазами участника — для `Ready` и `GuildCreated` (Р21): структура
  без участников и присутствия; только каналы, которые участник видит, и
  активные ветки, где он участник (Р360).
  """

  alias Kitsulan.Guilds.{Permissions, State}

  @type t :: %{
          guild: Kitsulan.Guilds.Guild.t(),
          channels: [Kitsulan.Guilds.Channel.t()],
          roles: [Kitsulan.Guilds.Role.t()],
          emojis: [Kitsulan.Guilds.Emoji.t()],
          stickers: [Kitsulan.Guilds.Sticker.t()],
          self_member: Kitsulan.Guilds.Member.t(),
          member_count: non_neg_integer(),
          online_count: non_neg_integer(),
          lobby: %{version: non_neg_integer(), page: Kitsulan.Page.V1.Page.t()},
          voice_states: [map()],
          threads: [Kitsulan.Threads.view()]
        }

  @spec for_user(State.t(), non_neg_integer()) :: t()
  def for_user(%State{} = state, user_id) do
    %{
      guild: state.guild,
      channels: state.channels |> Map.values() |> Enum.filter(&visible?(state, user_id, &1.id)),
      roles: Map.values(state.roles),
      # Свои эмодзи (Р292) видят все участники.
      emojis: Kitsulan.Guilds.Emojis.list(state),
      stickers: Kitsulan.Guilds.Stickers.list(state),
      self_member: Map.fetch!(state.members, user_id),
      member_count: map_size(state.members),
      online_count: MapSet.size(state.online),
      lobby: state.lobby,
      # Кто сейчас в голосе (Ш7, Р258) — в видимых каналах.
      voice_states: Kitsulan.Guilds.Voice.states_for(state, user_id),
      # Активные ветки, где он участник (Р360); все видимые — по подписке на ветки.
      threads: joined_threads(state, user_id)
    }
  end

  defp joined_threads(state, user_id) do
    joined = for {_id, thread} <- state.threads, Map.has_key?(thread.members, user_id), do: thread
    Kitsulan.Threads.visible(state, Kitsulan.Threads.with_counts(joined), user_id)
  end

  @spec visible?(State.t(), non_neg_integer(), non_neg_integer()) :: boolean()
  def visible?(state, user_id, channel_id) do
    Permissions.has?(Permissions.in_channel(state, user_id, channel_id), :view_channel)
  end
end
