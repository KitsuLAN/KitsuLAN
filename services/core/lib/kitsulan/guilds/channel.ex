defmodule Kitsulan.Guilds.Channel do
  @moduledoc "Канал гильдии. Переопределения прав — `overwrites` (без своих — от категории, Р34)."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  # Числа — значения guild.v1.ChannelKind.
  schema "channels" do
    field :guild_id, :id
    field :parent_id, :id
    field :kind, Ecto.Enum, values: [text: 1, voice: 2, category: 3]
    field :name, :string
    field :topic, :string, default: ""
    field :position, :integer, default: 0
    field :overwrites, {:array, :any}, virtual: true, default: []
    timestamps()
  end
end
