defmodule Kitsulan.Direct.Channel do
  @moduledoc """
  Личный канал (Р25, Р84): упорядоченная пара — один канал на двоих. Поток —
  `Kitsulan.Messages.Stream`, взгляд каждого из двоих —
  `Kitsulan.Direct.Participant`.
  """
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "direct_channels" do
    field :low_user_id, :id
    field :high_user_id, :id
  end

  @doc "Строка канала для пары в любом порядке."
  @spec pair(non_neg_integer(), non_neg_integer(), non_neg_integer()) :: t()
  def pair(id, a, b), do: %__MODULE__{id: id, low_user_id: min(a, b), high_user_id: max(a, b)}
end
