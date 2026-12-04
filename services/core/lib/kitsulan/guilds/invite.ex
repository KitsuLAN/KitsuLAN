defmodule Kitsulan.Guilds.Invite do
  @moduledoc "Инвайт гильдии. Код хранится открыто: им и делятся."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:code, :string, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec]
  schema "guild_invites" do
    field :guild_id, :id
    field :channel_id, :id
    field :inviter_id, :id
    field :expires_at, :utc_datetime_usec
    field :max_uses, :integer, default: 0
    field :uses, :integer, default: 0
    # Временное членство (паритет 2.2, Р362).
    field :temporary, :boolean, default: false
    timestamps()
  end
end
