defmodule Kitsulan.Guilds.Guild do
  @moduledoc "Гильдия."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  schema "guilds" do
    # Версия структуры: сообщество, каналы, роли, права каналов (Р86).
    field :version, :integer, default: 0
    field :name, :string
    field :description, :string, default: ""
    field :icon_blake3, :binary
    field :owner_id, :id

    # Уровень уведомлений для тех, кто не выбрал свой; :inherit — как :all.
    field :default_notification_level, Ecto.Enum,
      values: [inherit: 0, all: 1, mentions: 2, none: 3],
      default: :inherit

    # Пауза инвайтов (Р44).
    field :message_history_cutoff_ms, :integer, default: 0
    field :visits_enabled, :boolean, default: false
    field :invites_paused, :boolean, default: false

    # Вход с главной инстанса без инвайта (Р114): согласие сообщества.
    field :join_from_home, :boolean, default: false

    # Наследники (Р288, `Kitsulan.Guilds.Heirs`): очередь до трёх участников и через сколько дней
    # без входа владельца передать владение (0 — за отсутствие не передавать).
    field :heir_ids, {:array, :integer}, default: []
    field :inherit_after_days, :integer, default: 90

    # Картинки сообщества (Р289, `Kitsulan.Guilds.Images`): баннер, заставка приглашения и фон карточки
    # приглашения в чате — BLAKE3 в `kitsulan:instance` и размеры из Kitsunebi.
    field :banner_blake3, :binary
    field :banner_width, :integer
    field :banner_height, :integer
    field :detached_banner, :boolean, default: false
    field :splash_blake3, :binary
    field :splash_width, :integer
    field :splash_height, :integer

    field :splash_card_alignment, Ecto.Enum,
      values: [center: 1, left: 2, right: 3],
      default: :center

    field :embed_splash_blake3, :binary
    field :embed_splash_width, :integer
    field :embed_splash_height, :integer

    # Системный канал (паритет 2.3, Р364): текстовый или новостной, туда — «участник вошёл», если не выключено.
    field :system_channel_id, :id
    field :suppress_join_notices, :boolean, default: false

    # AFK-канал — голосовой; переносит себя сам клиент, когда человек молчит дольше `afk_timeout_s`.
    field :afk_channel_id, :id
    field :afk_timeout_s, :integer, default: 300

    # Корону владельца не показывать — только для клиента.
    field :hide_owner_crown, :boolean, default: false

    # «Гибкие имена» каналов (`Kitsulan.Guilds.ChannelNames`): выключены — имена текстовых и новостных каналов
    # по правилам Fluxer. Новое сообщество — без них; у прежних включены (миграция).
    field :flexible_channel_names, :boolean, default: false

    # Уровень проверки (`Kitsulan.Guilds.Verification`): кто без ролей может писать.
    field :verification_level, Ecto.Enum,
      values: [none: 0, low: 1, medium: 2, high: 3],
      default: :none

    # 18+ у всего сообщества и предупреждение о содержимом (`Kitsulan.Guilds.Mature`); текст пуст — обычный текст
    # клиента.
    field :nsfw, :boolean, default: false
    field :content_warning, :boolean, default: false
    field :content_warning_text, :string, default: ""

    # Личные сообщения от участников запрещены: для них сообщество не общее (`Kitsulan.Direct`).
    field :media_filter_required, :boolean, virtual: true, default: false
    field :explicit_content_filter, :integer, default: 0
    field :allow_emoji_cloning, :boolean, default: false
    field :allow_sticker_cloning, :boolean, default: false
    field :member_dms_disabled, :boolean, default: false

    # Свой адрес сообщества (Р364): код его инвайта с `vanity` (`Kitsulan.Guilds.Vanity`); `nil` — нет.
    field :vanity_code, :string

    # Второй фактор от модераторов обязателен (Р364, `Kitsulan.Guilds.TwoFactor`).
    field :second_factor_required, :boolean, default: false

    # Мягкое удаление (REVIEW_db.md § 7.3): сообщество уже недоступно, уборка
    # (Kitsulan.Janitor) стирает его порциями.
    field :deleted_at, :utc_datetime_usec

    timestamps()
  end
end
