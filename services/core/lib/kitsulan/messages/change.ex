defmodule Kitsulan.Messages.Change do
  @moduledoc "Изменение канала в журнале: `:upsert` — создано или изменено, `:delete` — надгробие."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "channel_changes" do
    field :channel_id, :id, primary_key: true
    field :pts, :integer, primary_key: true
    field :op, Ecto.Enum, values: [upsert: 1, delete: 2]
    field :message_ids, {:array, :integer}
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
