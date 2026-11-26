defmodule Kitsulan.Settings do
  @moduledoc """
  Личные настройки пользователя, общие для его устройств (settings.v1).
  Пока — уведомления гильдий и каналов (Р45).

  Изменение идёт через процесс гильдии (`Kitsulan.Settings.Commands`): он
  единственный писатель строк своей гильдии, держит в памяти, кто отключил
  @everyone и упоминания ролей, и рассылает `NotificationSettingsUpdated`
  устройствам пользователя.
  """

  import Ecto.Query

  alias Kitsulan.Guilds.Server
  alias Kitsulan.Repo
  alias Kitsulan.Settings.{Commands, NotificationSetting}

  @doc "Все настройки уведомлений пользователя — для `Ready`."
  @spec notification_settings(non_neg_integer()) :: [NotificationSetting.t()]
  def notification_settings(user_id),
    do: Repo.all(from s in NotificationSetting, where: s.user_id == ^user_id)

  @doc """
  Поставить или заменить настройку гильдии (`channel_id` 0) или канала.
  Офлайн-действие по времени (Р23): если уже есть более новое изменение —
  `applied: false` и текущая настройка.
  """
  @spec set_notifications(non_neg_integer(), map()) ::
          {:ok, %{setting: NotificationSetting.t(), applied: boolean()}}
          | {:error, Kitsulan.Error.t()}
  def set_notifications(user_id, %{guild_id: guild_id} = attrs),
    do: Server.run(guild_id, &Commands.set_notifications(&1, user_id, attrs))
end
