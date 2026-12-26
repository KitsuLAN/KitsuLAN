defmodule Kitsulan.Identity.Device do
  @moduledoc "Устройство = сессия. В базе только SHA-256 токена."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  # Числа — значения common.v1.ClientKind.
  schema "devices" do
    field :user_id, :id
    field :name, :string, default: ""

    field :client_kind, Ecto.Enum,
      values: [unspecified: 0, desktop: 1, web: 2, mobile: 3, bot: 4],
      default: :unspecified

    field :notification_preview, :integer, default: 1
    field :client_version, :string, default: ""
    field :token_hash, :binary, redact: true
    field :last_seen_at, :utc_datetime_usec
    field :reactivation_until, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec
    timestamps()
  end
end
