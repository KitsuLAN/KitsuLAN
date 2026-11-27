defmodule Kitsulan.Messages.Revision do
  @moduledoc "Прежняя версия сообщения (Р42): текст и когда он появился."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :id, autogenerate: false}
  schema "message_revisions" do
    field :channel_id, :id
    field :message_id, :id
    field :content, :string
    field :created_at, :utc_datetime_usec
  end
end
