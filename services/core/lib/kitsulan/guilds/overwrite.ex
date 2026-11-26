defmodule Kitsulan.Guilds.Overwrite do
  @moduledoc "Переопределение прав канала для роли или участника."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  # Числа — значения guild.v1.OverwriteTarget.
  schema "permission_overwrites" do
    field :channel_id, :id, primary_key: true
    field :target, Ecto.Enum, values: [role: 1, member: 2], primary_key: true
    field :target_id, :id, primary_key: true
    field :allow, :integer, default: 0
    field :deny, :integer, default: 0
  end
end
