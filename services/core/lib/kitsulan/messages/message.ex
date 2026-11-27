defmodule Kitsulan.Messages.Message do
  @moduledoc "Сообщение канала. Id — Snowflake: внутри канала строго растёт."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "messages" do
    field :channel_id, :id
    field :guild_id, :id
    field :author_id, :id
    field :content, :string
    field :edited_at, :utc_datetime_usec
    field :edit_issued_at_ms, :integer, default: 0
    field :reply_to_id, :id
    field :mention_user_ids, {:array, :integer}, default: []
    field :mention_role_ids, {:array, :integer}, default: []
    field :mention_everyone, :boolean, default: false
    field :nonce, Kitsulan.UInt64, default: 0
    field :created_pts, :integer

    # Сводка реакций (Р75): эмодзи в порядке появления и сколько каждым.
    field :reaction_emojis, {:array, :string}, default: []
    field :reaction_counts, {:array, :integer}, default: []
    field :pinned_at, :utc_datetime_usec

    # Кто чем отреагировал: user_id => [эмодзи] — только для тех, кому
    # сообщение уходит (`Kitsulan.Messages.Store.with_reactions/2` и
    # `with_reactors/1`); по нему `Reaction.me` глазами получателя.
    field :reacted, :map, virtual: true, default: %{}
    timestamps(updated_at: false)
  end

  @doc "Сообщение глазами одного получателя: чужие реакции не нужны."
  @spec for_viewer(t(), non_neg_integer()) :: t()
  def for_viewer(%__MODULE__{} = message, viewer_id),
    do: %{message | reacted: Map.take(message.reacted, [viewer_id])}
end
