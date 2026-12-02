defmodule Kitsulan.Identity.LoginHandoff do
  @moduledoc "Просьба войти с другого устройства (`Kitsulan.Identity.Handoff`). Код и секрет опроса — SHA-256."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "login_handoffs" do
    field :code_hash, :binary, primary_key: true
    field :poll_secret_hash, :binary, redact: true

    field :device_name, :string, default: ""

    field :client_kind, Ecto.Enum,
      values: [unspecified: 0, desktop: 1, web: 2, mobile: 3, bot: 4],
      default: :unspecified

    field :client_version, :string, default: ""
    field :remote_ip, :string, default: ""

    field :viewer_id, :id
    field :lookups, :integer, default: 0

    field :state, Ecto.Enum, values: [pending: 0, approved: 1, denied: 2], default: :pending
    field :approver_id, :id
    field :approver_device_id, :id

    field :expires_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
