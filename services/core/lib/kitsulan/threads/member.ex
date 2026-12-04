defmodule Kitsulan.Threads.Member do
  @moduledoc """
  Участник ветки (Р360): когда вступил (последний раз), писал ли в ветку или создал её (`interacted`), как
  ветка его уведомляет (`notify`: `:inherit` — как канал) и заглушена ли (`muted_until` nil — пока не снимут).
  Ушёл из сообщества — ушёл и из веток: строку уносит внешний ключ на участие.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "thread_members" do
    field :thread_id, :id, primary_key: true
    field :user_id, :id, primary_key: true
    field :guild_id, :id
    field :joined_at, :utc_datetime_usec
    field :interacted, :boolean, default: false

    field :notify, Ecto.Enum,
      values: [inherit: 0, all: 1, mentions: 2, none: 3],
      default: :inherit

    field :muted, :boolean, default: false
    field :muted_until, :utc_datetime_usec
  end
end
