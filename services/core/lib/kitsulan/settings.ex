defmodule Kitsulan.Settings do
  @moduledoc """
  Личные настройки пользователя, общие для его устройств (settings.v1):
  уведомления гильдий и каналов (Р45) и настройки аккаунта (Р41, Р46).
  Всё — у аккаунта на сервере: потеря устройства ничего не уносит.

  Изменение идёт через процесс гильдии (`Kitsulan.Settings.Commands`): он
  единственный писатель строк своей гильдии, держит в памяти, кто отключил
  @everyone и упоминания ролей, и рассылает `NotificationSettingsUpdated`
  устройствам пользователя.
  """

  import Ecto.Query

  alias Kitsulan.{OfflineAction, Repo}
  alias Kitsulan.Direct.{Participant}
  alias Kitsulan.Direct.Commands, as: DirectCommands
  alias Kitsulan.Direct.Server, as: DirectServer
  alias Kitsulan.Guilds.Server
  alias Kitsulan.Settings.{Commands, NotificationSetting, UserSetting}

  @nsfw_displays [:default, :show, :warn, :hide]

  @doc "Все настройки уведомлений пользователя — для `Ready`: гильдии и личные каналы."
  @spec notification_settings(non_neg_integer()) :: [NotificationSetting.t()]
  def notification_settings(user_id) do
    direct =
      Repo.all(
        from p in Participant, where: p.user_id == ^user_id and p.settings_updated_at_ms > 0
      )

    Repo.all(from s in NotificationSetting, where: s.user_id == ^user_id) ++
      Enum.map(direct, &DirectCommands.setting/1)
  end

  @doc """
  Поставить или заменить настройку гильдии (`channel_id` 0) или канала.
  Офлайн-действие по времени (Р23): если уже есть более новое изменение —
  `applied: false` и текущая настройка.
  """
  @spec set_notifications(non_neg_integer(), map()) ::
          {:ok, %{setting: NotificationSetting.t(), applied: boolean()}}
          | {:error, Kitsulan.Error.t()}
  # Личный канал (Р52) — его процесс; настройка — в строке участника.
  def set_notifications(user_id, %{guild_id: 0, channel_id: channel_id} = attrs),
    do: DirectServer.run(channel_id, &DirectCommands.set_notifications(&1, user_id, attrs))

  def set_notifications(user_id, %{guild_id: guild_id} = attrs),
    do: Server.run(guild_id, &Commands.set_notifications(&1, user_id, attrs))

  @doc "Настройки аккаунта; строки нет — по умолчанию."
  @spec user_settings(non_neg_integer()) :: UserSetting.t()
  def user_settings(user_id),
    do: Repo.get(UserSetting, user_id) || %UserSetting{user_id: user_id}

  @doc """
  Заменить настройки аккаунта. Офлайн-действие по времени (Р23). Писателей
  несколько — устройства пользователя, поэтому сравнение времени — в самой
  базе, одним запросом: одновременные запросы не перебьют более позднее.
  """
  @spec set_user_settings(non_neg_integer(), map()) ::
          {:ok, %{setting: UserSetting.t(), applied: boolean()}} | {:error, Kitsulan.Error.t()}
  def set_user_settings(user_id, %{nsfw_display: display} = attrs)
      when display in @nsfw_displays do
    issued = OfflineAction.issued_at(attrs.issued_at_ms)

    {count, _} =
      Repo.insert_all(
        UserSetting,
        [%{user_id: user_id, nsfw_display: display, updated_at_ms: issued}],
        on_conflict:
          from(s in UserSetting,
            where: s.updated_at_ms <= ^issued,
            update: [set: [nsfw_display: ^display, updated_at_ms: ^issued]]
          ),
        conflict_target: :user_id
      )

    setting = user_settings(user_id)

    if count == 1 do
      Phoenix.PubSub.broadcast(
        Kitsulan.PubSub,
        "user:#{user_id}",
        {:user_settings_changed, setting}
      )
    end

    {:ok, %{setting: setting, applied: count == 1}}
  end

  def set_user_settings(_user_id, _attrs),
    do: {:error, Kitsulan.Error.invalid("nsfw_display", "неизвестный способ показа NSFW")}
end
