defmodule Kitsulan.Direct.Participant do
  @moduledoc """
  Участник личного канала: кто (`user_id`) и с кем (`peer_id`). Видит ли он
  канал (`visible`) — собеседник видит с первого сообщения. Отсчёт
  непрочитанного — от `joined_at`. Уведомления канала (Р52) — в общей
  таблице настроек (`Kitsulan.Settings.NotificationSetting`, `guild_id` nil).
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "direct_participants" do
    # Версия потока аккаунта участника при последнем изменении (Р87).
    field :version, :integer, default: 0
    field :channel_id, :id, primary_key: true
    field :user_id, :id, primary_key: true
    field :peer_id, :id
    field :visible, :boolean, default: false
    field :joined_at, :utc_datetime_usec
    # Для ReadStates: ролей в личном канале нет.
    field :role_ids, {:array, :any}, virtual: true, default: []
  end
end
