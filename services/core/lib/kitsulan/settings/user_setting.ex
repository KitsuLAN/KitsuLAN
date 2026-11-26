defmodule Kitsulan.Settings.UserSetting do
  @moduledoc """
  Настройки аккаунта (settings.v1.UserSettings) — у аккаунта, а не у
  устройства (Р46). Строки нет — всё по умолчанию.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:user_id, :id, autogenerate: false}
  schema "user_settings" do
    # Как показывать каналы NSFW (Р41); :default — как :warn.
    field :nsfw_display, Ecto.Enum,
      values: [default: 0, show: 1, warn: 2, hide: 3],
      default: :default

    field :updated_at_ms, :integer, default: 0
  end
end
