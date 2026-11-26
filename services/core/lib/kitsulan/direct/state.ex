defmodule Kitsulan.Direct.State do
  @moduledoc "Состояние личного канала в его процессе: два участника и глушение «печатает…»."

  import Ecto.Query

  alias Kitsulan.Direct.Participant
  alias Kitsulan.Repo

  @type t :: %__MODULE__{
          channel_id: non_neg_integer(),
          participants: %{non_neg_integer() => Participant.t()},
          typing: %{non_neg_integer() => integer()}
        }

  defstruct [:channel_id, participants: %{}, typing: %{}]

  @spec load(non_neg_integer()) :: {:ok, t()} | :not_found
  def load(channel_id) do
    case Repo.all(from p in Participant, where: p.channel_id == ^channel_id) do
      [] ->
        :not_found

      participants ->
        {:ok,
         %__MODULE__{
           channel_id: channel_id,
           participants: Map.new(participants, &{&1.user_id, &1})
         }}
    end
  end
end
