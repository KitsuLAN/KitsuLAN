defmodule Kitsulan.Reports.Note do
  @moduledoc "Заметка администратора к жалобе (Р365): только добавляется, уходит вместе с жалобой."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :id, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec, updated_at: false]

  schema "report_notes" do
    field :report_id, :id
    field :author_id, :id
    field :body, :string
    timestamps()
  end
end
