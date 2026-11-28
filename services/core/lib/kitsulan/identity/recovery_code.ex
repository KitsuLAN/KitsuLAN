defmodule Kitsulan.Identity.RecoveryCode do
  @moduledoc "Одноразовый код восстановления. В базе только SHA-256."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "recovery_codes" do
    field :user_id, :id, primary_key: true
    field :code_hash, :binary, primary_key: true
    field :used_at, :utc_datetime_usec

    # Код сброса доступа от администратора действует сутки (Ш9а, П2); свои коды — бессрочно.
    field :expires_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
