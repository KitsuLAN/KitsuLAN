defmodule Kitsulan.Instance.Settings do
  @moduledoc "Настройки инстанса — одна строка (`id = 1`)."
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, :integer, autogenerate: false}
  @timestamps_opts [type: :utc_datetime_usec]

  # Числа — значения instance.v1.RegistrationMode.
  @registration_modes [open: 1, invite_only: 2, closed: 3]

  schema "instance_settings" do
    field :name, :string
    field :registration_mode, Ecto.Enum, values: @registration_modes
    field :setup_completed_at, :utc_datetime_usec
    # Срок журнала изменений каналов (Р38).
    field :change_log_days, :integer, default: 30
    # Визитка до входа (Р111): строка описания.
    field :description, :string, default: ""
    timestamps()
  end

  def registration_modes, do: Keyword.keys(@registration_modes)
end
