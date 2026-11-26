defmodule Kitsulan.Guilds.Guild do
  @moduledoc "Гильдия."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "guilds" do
    field :name, :string
    field :description, :string, default: ""
    field :icon_blake3, :binary
    field :owner_id, :id
    timestamps()
  end
end
