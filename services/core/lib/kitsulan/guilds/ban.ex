defmodule Kitsulan.Guilds.Ban do
  @moduledoc "Бан пользователя в гильдии (Р35)."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "bans" do
    field :guild_id, :id, primary_key: true
    field :user_id, :id, primary_key: true
    field :reason, :string, default: ""
    field :banned_by_id, :id

    # Бан на срок (паритет 2.2): когда снимется сам; nil — бессрочный.
    field :expires_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
