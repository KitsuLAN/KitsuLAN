defmodule Kitsulan.Settings.NotificationSetting do
  @moduledoc """
  Уведомления пользователя для гильдии целиком (`channel_id` nil) или одного
  её канала (settings.v1.NotificationSettings). `level` — `:inherit` (канал —
  как категория, затем гильдия, гильдия — как `Guild.default_notification_level`), `:all`,
  `:mentions`, `:none`. `collapsed` — только у канала (свёрнутая категория),
  `hide_muted_channels` и подавления — только у гильдии целиком.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "notification_settings" do
    # Версия потока аккаунта при последнем изменении (Р87).
    field :version, :integer, default: 0
    field :guild_id, :id
    field :user_id, :id
    field :channel_id, :id
    field :level, Ecto.Enum, values: [inherit: 0, all: 1, mentions: 2, none: 3], default: :inherit

    field :unread_badges, Ecto.Enum,
      values: [inherit: 0, all: 1, mentions: 2, none: 3],
      default: :inherit

    field :hide_new_posts, :boolean, default: false
    field :muted, :boolean, default: false
    field :muted_until, :utc_datetime_usec
    field :suppress_everyone, :boolean, default: false
    field :suppress_roles, :boolean, default: false
    field :hide_unread_badge, :boolean, default: false
    field :hide_muted_channels, :boolean, default: false
    field :collapsed, :boolean, default: false
    field :updated_at, :utc_datetime_usec
  end
end
