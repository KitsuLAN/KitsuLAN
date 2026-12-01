defmodule Kitsulan.Repo.Migrations.InstanceFileLimits do
  use Ecto.Migration

  # Пределы файлов (Р299) — из окружения ядра в настройки инстанса: их меняет администратор в панели
  # или `kitsulan-admin settings`. Значения по умолчанию — прежние.
  def change do
    alter table(:instance_settings) do
      add :max_attachment_bytes, :bigint, null: false, default: 4 * 1024 * 1024 * 1024
      add :large_attachment_bytes, :bigint, null: false, default: 50 * 1024 * 1024
      add :large_quota_user_bytes, :bigint, null: false, default: 8 * 1024 * 1024 * 1024
      add :large_quota_guild_bytes, :bigint, null: false, default: 32 * 1024 * 1024 * 1024
      add :link_previews, :boolean, null: false, default: true
    end
  end
end
