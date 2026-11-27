defmodule Kitsulan.Settings.UserSetting do
  @moduledoc """
  Настройки аккаунта (settings.v1.UserSettings) — у аккаунта, а не у
  устройства (Р46). Строки нет — всё по умолчанию клиента.

  `fields` — поля со временем своего последнего изменения
  (`Kitsulan.Settings.AccountFields`). `preferences` — блок настроек
  клиента, ядро его не разбирает; пишется сравнением `preferences_version`.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:user_id, :id, autogenerate: false}
  schema "user_settings" do
    # Версия потока аккаунта при последнем изменении (Р87).
    field :version, :integer, default: 0
    field :fields, Kitsulan.Settings.AccountFields, default: %{}
    # nil — блока нет.
    field :preferences, :binary

    # Растёт с каждой записью `preferences`; 0 — их ещё не писали.
    field :preferences_version, :integer, default: 0

    # Время действия последнего изменения; 0 — не менялись.
    field :updated_at_ms, :integer, default: 0
  end
end
