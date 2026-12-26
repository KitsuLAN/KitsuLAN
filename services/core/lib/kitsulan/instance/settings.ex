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
    field :directory_applications_paused, :boolean, default: false
    field :allow_user_applications, :boolean, default: false
    field :max_saved_media, :integer, default: 200
    field :max_bookmarks, :integer, default: 300
    field :change_log_days, :integer, default: 30

    # Визитка до входа (Р111): строка описания; значок и фон экрана входа (Р291) — BLAKE3 картинок
    # в `kitsulan:instance` (`Kitsulan.Files.ImageFields`).
    field :description, :string, default: ""
    field :icon_blake3, :binary
    field :background_blake3, :binary

    # Администрирование (Ш9а): срок жизни устройств (Р152), журнала (Р149), сброс доступа
    # администратором (Р12).
    field :device_ttl_days, :integer, default: 180
    field :audit_log_days, :integer, default: 90
    field :admin_recovery, :boolean, default: true

    # Администратору — вход с кодом из приложения обязательно (Ш5.5а, П12).
    field :admin_totp_required, :boolean, default: false

    # Файлы (Р299, прежде — окружение ядра): предел вложения и с какого размера оно большое (Р219),
    # квоты больших файлов человека и сообщества (Р228), превью ссылок (Ш6в).
    field :max_attachment_bytes, :integer, default: 4 * 1024 * 1024 * 1024
    field :large_attachment_bytes, :integer, default: 50 * 1024 * 1024
    field :large_quota_user_bytes, :integer, default: 8 * 1024 * 1024 * 1024
    field :large_quota_guild_bytes, :integer, default: 32 * 1024 * 1024 * 1024
    field :link_previews, :boolean, default: true

    # Публичные файлы (Р307): каналы «Релизы» сообществ публикуют файлы, читаемые без входа.
    field :public_files, :boolean, default: false

    # Короткие ссылки на чужие сайты (Р340); на свои адреса — всегда.
    field :external_short_links, :boolean, default: false

    # Трекер сообщества (Р357): `.torrent`-вложения и magnet-ссылки сообщений сводит узел файлов.
    field :torrent_tracker, :boolean, default: false

    # Потолки голоса и видео (Ш7г, Р323): бит/с, людей (0 — без предела), точки, кадры/с.
    field :max_voice_bitrate, :integer, default: 128_000
    field :max_broadcasts, :integer, default: 0
    field :max_broadcast_viewers, :integer, default: 0
    field :max_voice_participants, :integer, default: 0
    field :max_screen_share_height, :integer, default: 1080
    field :max_screen_share_fps, :integer, default: 60
    field :max_screen_share_bitrate, :integer, default: 9_000_000
    field :max_camera_height, :integer, default: 720

    # Жалобы (Р365): сколько дней хранить решённые; адрес правил инстанса — ссылка в формах жалоб
    # (пусто — без ссылки).
    field :report_retention_days, :integer, default: 365
    field :rules_url, :string, default: ""
    timestamps()
  end

  def registration_modes, do: Keyword.keys(@registration_modes)
end
