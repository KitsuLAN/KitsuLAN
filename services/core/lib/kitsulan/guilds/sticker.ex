defmodule Kitsulan.Guilds.Sticker do
  @moduledoc "Стикер сообщества (Р292): имя, описание, теги, картинка в `kitsulan:instance`."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "guild_stickers" do
    field :guild_id, :id
    field :name, :string
    field :description, :string, default: ""
    field :tags, {:array, :string}, default: []
    field :blake3, :binary
    field :animated, :boolean, default: false
    field :creator_id, :id
    timestamps()
  end
end
