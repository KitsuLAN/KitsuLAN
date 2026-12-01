defmodule Kitsulan.Instance.Invite do
  @moduledoc "Приглашение на инстанс. В базе только SHA-256 кода; отозванное (Р298) не тратится."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "instance_invites" do
    field :code_hash, :binary
    field :created_by_id, :id
    field :expires_at, :utc_datetime_usec
    field :max_uses, :integer, default: 0
    field :uses, :integer, default: 0
    field :revoked_at, :utc_datetime_usec
    timestamps()
  end
end
