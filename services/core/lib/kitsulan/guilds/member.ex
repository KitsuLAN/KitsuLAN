defmodule Kitsulan.Guilds.Member do
  @moduledoc "Участие пользователя в гильдии. Роли кроме @everyone — `role_ids`."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "members" do
    field :guild_id, :id, primary_key: true
    field :user_id, :id, primary_key: true
    field :nickname, :string, default: ""
    field :joined_at, :utc_datetime_usec
    field :role_ids, {:array, :any}, virtual: true, default: []
  end
end
