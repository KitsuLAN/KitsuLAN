defmodule Kitsulan.Identity.User do
  @moduledoc "Пользователь — Snowflake инстанса; handle и имя — атрибуты (Р8)."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "users" do
    field :handle, :string
    field :display_name, :string, default: ""
    field :avatar_blake3, :binary
    field :flags, :integer, default: 0
    timestamps()
  end
end
