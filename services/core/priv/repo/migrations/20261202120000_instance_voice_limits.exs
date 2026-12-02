defmodule Kitsulan.Repo.Migrations.InstanceVoiceLimits do
  use Ecto.Migration

  # Потолки голоса и видео (Ш7г, Р323) — в настройках инстанса, их меняет администратор в панели или
  # `kitsulan-admin settings`; прежде предел битрейта и людей в голосе брались из окружения. Числа по
  # умолчанию — без замера: звук 128 кбит/с, людей в голосе — без предела (0), показ экрана 1080p,
  # 60 кадров/с, 9 Мбит/с, камера 720p.
  def change do
    alter table(:instance_settings) do
      add :max_voice_bitrate, :integer, null: false, default: 128_000
      add :max_voice_participants, :integer, null: false, default: 0
      add :max_screen_share_height, :integer, null: false, default: 1080
      add :max_screen_share_fps, :integer, null: false, default: 60
      add :max_screen_share_bitrate, :integer, null: false, default: 9_000_000
      add :max_camera_height, :integer, null: false, default: 720
    end
  end
end
