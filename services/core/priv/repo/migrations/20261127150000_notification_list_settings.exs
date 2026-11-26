defmodule Kitsulan.Repo.Migrations.NotificationListSettings do
  use Ecto.Migration

  # Ш5.2в, часть 4: вид списка каналов — у аккаунта, а не у устройства (Р46):
  # свёрнутые категории (строка канала) и «скрывать заглушённые» (строка
  # гильдии). Офлайн-действие по времени строки, как остальные её поля.
  def change do
    alter table(:notification_settings) do
      add :collapsed, :boolean, null: false, default: false
      add :hide_muted_channels, :boolean, null: false, default: false
    end
  end
end
