defmodule Kitsulan.Messages.ChannelState do
  @moduledoc """
  Голова потока канала: последний `pts` и последнее сообщение; последний
  выданный id — id сообщений канала только растут: id узла не больше него —
  id выдаёт запасной генератор базы (Р313); горизонт — самый старый `pts`, от
  которого журнал ещё даёт разницу (его сдвигает уборка, `Kitsulan.Janitor`).
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:channel_id, :id, autogenerate: false}
  schema "channel_states" do
    field :pts, :integer, default: 0
    field :last_message_id, :integer, default: 0
    field :last_issued_id, :integer, default: 0
    field :horizon_pts, :integer, default: 0
  end
end
