defmodule Kitsulan.Identity.PasskeyRelay do
  @moduledoc "Ответ ключа через ядро (`Kitsulan.Identity.PasskeyRelays`). Код и секрет опроса — SHA-256."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "passkey_relays" do
    field :code_hash, :binary, primary_key: true
    field :poll_secret_hash, :binary, redact: true

    field :kind, Ecto.Enum, values: [get: 1, create: 2]
    field :challenge_hash, :binary, redact: true

    # Варианты ключа — сообщение контракта (`PasskeyRequestOptions` или `PasskeyCreationOptions`).
    field :options, :binary

    field :device_name, :string, default: ""

    field :client_kind, Ecto.Enum,
      values: [unspecified: 0, desktop: 1, web: 2, mobile: 3, bot: 4],
      default: :unspecified

    field :client_version, :string, default: ""
    field :remote_ip, :string, default: ""

    field :lookups, :integer, default: 0

    # Ответ ключа — `PasskeyAssertion` или `PasskeyAttestation`; `nil` — ещё не ответили.
    field :response, :binary, redact: true

    field :expires_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
