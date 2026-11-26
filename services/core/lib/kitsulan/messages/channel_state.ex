defmodule Kitsulan.Messages.ChannelState do
  @moduledoc "Состояние потока канала: последний `pts` и последнее сообщение."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:channel_id, :id, autogenerate: false}
  schema "channel_states" do
    field :pts, :integer, default: 0
    field :last_message_id, :integer, default: 0
  end
end
