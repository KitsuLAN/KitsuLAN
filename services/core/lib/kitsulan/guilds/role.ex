defmodule Kitsulan.Guilds.Role do
  @moduledoc "Роль. У @everyone `id == guild_id`, `position` 0; выше позиция — сильнее роль."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "roles" do
    field :guild_id, :id
    field :bot_id, :id
    field :name, :string
    field :color, :integer, default: 0
    field :position, :integer, default: 0
    field :permissions, :integer, default: 0
    field :hoist_position, :integer
    field :hoist, :boolean, default: false
    field :mentionable, :boolean, default: false

    # Значок (Р292): картинка в `kitsulan:instance` или Unicode-эмодзи — одно из двух.
    field :icon_blake3, :binary
    field :unicode_emoji, :string, default: ""
    timestamps()
  end
end
