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
    field :invites_paused, :boolean, default: false

    # Вход с главной инстанса без инвайта (Р114): согласие сообщества.
    field :join_from_home, :boolean, default: false

    # Наследники (Р288, `Kitsulan.Guilds.Heirs`): очередь до трёх участников и через сколько дней
    # без входа владельца передать владение (0 — за отсутствие не передавать).
    field :heir_ids, {:array, :integer}, default: []
    field :inherit_after_days, :integer, default: 90

    # Мягкое удаление (REVIEW_db.md § 7.3): сообщество уже недоступно, уборка
    # (Kitsulan.Janitor) стирает его порциями.
    field :deleted_at, :utc_datetime_usec

    timestamps()
  end
end
