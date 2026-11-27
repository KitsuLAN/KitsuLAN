defmodule Kitsulan.Identity.Credential do
  @moduledoc "Способ входа. Пароль хранится строкой Argon2id."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  # Числа — значения identity.v1.CredentialKind.
  schema "credentials" do
    field :user_id, :id
    field :kind, Ecto.Enum, values: [password: 1, passkey: 2, email: 3, phone: 4]
    field :secret, :string, redact: true
    field :label, :string, default: ""
    field :can_login, :boolean, default: true
    field :can_recover, :boolean, default: false
    field :last_used_at, :utc_datetime_usec

    # Когда секрет задан или сменён последний раз (у пароля — смена пароля).
    field :secret_changed_at, :utc_datetime_usec

    # Перебор пароля (Р151): неудачи подряд и до какого времени вход закрыт.
    field :failed_attempts, :integer, default: 0
    field :locked_until, :utc_datetime_usec
    timestamps()
  end
end
