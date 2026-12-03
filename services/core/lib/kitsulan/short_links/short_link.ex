defmodule Kitsulan.ShortLinks.ShortLink do
  @moduledoc "Короткая ссылка `/s/<код>` (Р340): свой путь инстанса или чужой адрес (`external`)."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:code, :string, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec, updated_at: false]

  schema "short_links" do
    field :author_id, :id
    field :external, :boolean

    # Свой адрес — путь от `/`; чужой — полный адрес `http`/`https`.
    field :target, :string
    # nil — без срока.
    field :expires_at, :utc_datetime_usec
    timestamps()
  end
end
