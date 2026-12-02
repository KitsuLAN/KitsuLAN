defmodule Kitsulan.Relationships.Block do
  @moduledoc "Блокировка: `user_id` заблокировал `blocked_id`. Строка с `blocked: false` — снята."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "blocks" do
    # Версия потока аккаунта при последнем изменении (Р87).
    field :version, :integer, default: 0
    field :user_id, :id, primary_key: true
    field :blocked_id, :id, primary_key: true
    field :blocked, :boolean
    field :updated_at, :utc_datetime_usec
  end
end
