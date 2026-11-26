defmodule Kitsulan.Repo.Migrations.CreateDirectChannels do
  use Ecto.Migration

  # Ш4б: личные каналы 1:1 (Р25). Канал — строка `channels` без гильдии
  # (kind 4): сообщения, pts, журнал, прочитанное и версии правок работают
  # через те же внешние ключи.
  def change do
    execute "ALTER TABLE channels ALTER COLUMN guild_id DROP NOT NULL",
            "ALTER TABLE channels ALTER COLUMN guild_id SET NOT NULL"

    # Две строки на канал: участник и его собеседник.
    create table(:direct_participants, primary_key: false) do
      add :channel_id, references(:channels, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :peer_id, references(:users, type: :bigint, on_delete: :delete_all), null: false

      # Собеседник видит канал с первого сообщения, а не с открытия.
      add :visible, :boolean, null: false, default: false

      # Отсчёт непрочитанного по умолчанию — от создания канала.
      add :joined_at, :utc_datetime_usec, null: false

      # Уведомления канала (Р52): как NotificationSettings канала гильдии.
      add :level, :smallint, null: false, default: 0
      add :muted, :boolean, null: false, default: false
      add :muted_until_ms, :bigint, null: false, default: 0
      add :settings_updated_at_ms, :bigint, null: false, default: 0
    end

    # Один канал на пару.
    create unique_index(:direct_participants, [:user_id, :peer_id])
  end
end
