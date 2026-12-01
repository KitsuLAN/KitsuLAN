defmodule Kitsulan.Guilds.Emoji do
  @moduledoc "Свой эмодзи сообщества (Р292): имя, картинка в `kitsulan:instance`, анимация."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "guild_emojis" do
    field :guild_id, :id
    field :name, :string
    field :blake3, :binary
    field :animated, :boolean, default: false
    field :creator_id, :id
    timestamps()
  end
end
