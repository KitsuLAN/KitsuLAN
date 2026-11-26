defmodule Kitsulan.Repo.Migrations.AccountSettings do
  use Ecto.Migration

  # Ш5.2в, часть 1: настройки аккаунта по полям (Р46). У каждого поля — время
  # действия, изменившего его последним: изменения с разных устройств
  # сливаются по полям, а не затирают друг друга. Блок настроек клиента —
  # отдельно, с версией для записи сравнением.
  def up do
    alter table(:user_settings) do
      # Поле → [значение, время действия]; нет поля — умолчание клиента.
      add :fields, :map, null: false, default: fragment("'{}'::jsonb")
      add :preferences, :binary
      add :preferences_version, :bigint, null: false, default: 0
    end

    execute """
    UPDATE user_settings
    SET fields = jsonb_build_object('nsfw_display', jsonb_build_array(
          CASE nsfw_display WHEN 1 THEN 'show' WHEN 2 THEN 'warn' WHEN 3 THEN 'hide'
          ELSE 'default' END,
          updated_at_ms))
    WHERE updated_at_ms > 0
    """

    alter table(:user_settings) do
      remove :nsfw_display
    end
  end

  def down do
    alter table(:user_settings) do
      add :nsfw_display, :smallint, null: false, default: 0
    end

    execute """
    UPDATE user_settings
    SET nsfw_display = CASE fields->'nsfw_display'->>0
          WHEN 'show' THEN 1 WHEN 'warn' THEN 2 WHEN 'hide' THEN 3 ELSE 0 END
    """

    alter table(:user_settings) do
      remove :fields
      remove :preferences
      remove :preferences_version
    end
  end
end
