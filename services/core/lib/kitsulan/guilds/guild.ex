defmodule Kitsulan.Guilds.Guild do
  @moduledoc "Гильдия."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "guilds" do
    field :name, :string
    field :description, :string, default: ""
    field :icon_blake3, :binary
    field :owner_id, :id

    # Уровень уведомлений для тех, кто не выбрал свой; :inherit — как :all.
    field :default_notification_level, Ecto.Enum,
      values: [inherit: 0, all: 1, mentions: 2, none: 3],
      default: :inherit

    # Пауза инвайтов (Р44).
    field :invites_paused, :boolean, default: false

    timestamps()
  end
end
