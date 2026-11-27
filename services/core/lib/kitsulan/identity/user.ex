defmodule Kitsulan.Identity.User do
  @moduledoc "Пользователь — Snowflake инстанса; имя пользователя и отображаемое имя — атрибуты (Р8)."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "users" do
    # Версия потока аккаунта при последнем изменении профиля (Р87).
    field :version, :integer, default: 0
    field :username, :string
    field :display_name, :string, default: ""
    field :avatar_blake3, :binary
    field :flags, :integer, default: 0
    timestamps()
  end
end
