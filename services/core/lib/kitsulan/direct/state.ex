defmodule Kitsulan.Direct.State do
  @moduledoc """
  Процесс диалога хранит участников, состояние набора текста и звонка (Р283).
  Состав группы сверяется перед командами. voice_joins хранит состав при последней сверке голосовых подключений.
  """

  import Ecto.Query

  alias Kitsulan.Direct.Participant
  alias Kitsulan.Repo

  @type group_member :: %{
          channel_id: non_neg_integer(),
          user_id: non_neg_integer(),
          history_floor: non_neg_integer(),
          join_id: pos_integer(),
          visible: true
        }

  @type t :: %__MODULE__{
          channel_id: non_neg_integer(),
          group: boolean(),
          voice_joins: %{non_neg_integer() => group_member()},
          participants: %{non_neg_integer() => Participant.t() | group_member()},
          typing: %{non_neg_integer() => integer()},
          voice: Kitsulan.Voice.Connections.t(),
          call: Kitsulan.Direct.Call.t() | nil
        }

  defstruct [
    :channel_id,
    group: false,
    voice_joins: %{},
    participants: %{},
    typing: %{},
    voice: %Kitsulan.Voice.Connections{},
    call: nil
  ]

  @spec load(non_neg_integer()) :: {:ok, t()} | :not_found
  def load(channel_id) do
    case Repo.all(from p in Participant, where: p.channel_id == ^channel_id) do
      [] ->
        if Repo.exists?(from g in "direct_groups", where: g.id == ^channel_id),
          do: {:ok, %__MODULE__{channel_id: channel_id, group: true}},
          else: :not_found

      participants ->
        {:ok,
         %__MODULE__{
           channel_id: channel_id,
           participants: Map.new(participants, &{&1.user_id, &1})
         }}
    end
  end
end
