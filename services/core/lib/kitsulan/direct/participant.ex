defmodule Kitsulan.Direct.Participant do
  @moduledoc """
  Участник личного канала: кто (`user_id`) и с кем (`peer_id`). Видит ли он
  канал (`visible`) — собеседник видит с первого сообщения. Отсчёт
  непрочитанного — от `joined_at`. Уведомления канала (Р52) — здесь же.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "direct_participants" do
    field :channel_id, :id, primary_key: true
    field :user_id, :id, primary_key: true
    field :peer_id, :id
    field :visible, :boolean, default: false
    field :joined_at, :utc_datetime_usec
    field :level, Ecto.Enum, values: [inherit: 0, all: 1, mentions: 2, none: 3], default: :inherit
    field :muted, :boolean, default: false
    field :muted_until_ms, :integer, default: 0
    field :settings_updated_at_ms, :integer, default: 0
    # Для ReadStates: ролей в личном канале нет.
    field :role_ids, {:array, :any}, virtual: true, default: []
  end
end
