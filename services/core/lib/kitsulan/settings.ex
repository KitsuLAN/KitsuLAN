defmodule Kitsulan.Settings do
  @moduledoc """
  Личные настройки пользователя, общие для его устройств (settings.v1):
  уведомления гильдий и каналов (Р45) и настройки аккаунта (Р41, Р46): статус,
  язык, вид чата, папки гильдий и блок настроек клиента. Всё — у аккаунта на
  сервере: потеря устройства ничего не уносит.

  Изменение идёт через процесс гильдии (`Kitsulan.Settings.Commands`): он
  единственный писатель строк своей гильдии, держит в памяти, кто отключил
  @everyone и упоминания ролей, и рассылает `NotificationSettingsUpdated`
  устройствам пользователя.
  """

  import Ecto.Query

  alias Kitsulan.{Account, OfflineAction, Repo}
  alias Kitsulan.Direct.Commands, as: DirectCommands
  alias Kitsulan.Direct.Server, as: DirectServer
  alias Kitsulan.Guilds.{Channel, Guild, Server}

  alias Kitsulan.Settings.{
    AccountFields,
    Commands,
    CustomStatus,
    NotificationSetting,
    UserSetting
  }

  # Как у synced_preferences Fluxer.
  @max_preferences_bytes 512 * 1024

  @doc """
  Все настройки уведомлений пользователя — для `Ready`: сообщества, их
  каналы и личные каналы (`guild_id` nil).
  """
  @spec notification_settings(non_neg_integer()) :: [NotificationSetting.t()]
  def notification_settings(user_id) do
    # Мягко удалённые сообщества и каналы (Р85) не в счёт: их строки сотрёт
    # уборка. У личного канала нет ни сообщества, ни канала сообщества.
    Repo.all(
      from s in NotificationSetting,
        left_join: g in Guild,
        on: g.id == s.guild_id,
        left_join: c in Channel,
        on: c.id == s.channel_id,
        where: s.user_id == ^user_id and is_nil(g.deleted_at) and is_nil(c.deleted_at)
    )
  end

  # До 1.12 старый клиент менял только флаг сообщества. Не сбрасывать
  # новые уровни при изменении другого поля с такого устройства.
  @doc false
  def badge_level(%{unread_badges: level}, _) when level != :legacy, do: level
  def badge_level(%{hide_unread_badge: true}, _), do: :mentions
  def badge_level(%{channel_id: 0}, %{unread_badges: :mentions}), do: :inherit
  def badge_level(_, nil), do: :inherit
  def badge_level(_, current), do: current.unread_badges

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
    do: DirectServer.run(channel_id, {DirectCommands, :set_notifications, [user_id, attrs]})

  def set_notifications(user_id, %{guild_id: guild_id} = attrs),
    do: Server.run(guild_id, {Commands, :set_notifications, [user_id, attrs]})

  @doc "При новом участии применить выбор для будущих сообществ, включая повторный вход."
  def join_version!(user_id, guild_id) do
    # Как при записи настроек, сначала строка настроек, затем версия аккаунта.
    current = locked(user_id)
    version = Account.bump!(user_id)
    now = System.os_time(:millisecond)

    rules = [
      {:default_guilds_restricted, :restricted_guilds},
      {:bot_default_guilds_restricted, :bot_restricted_guilds}
    ]

    changes =
      for {default, key} <- rules,
          {closed, _} = Map.get(current.fields, default, {false, 0}),
          {ids, at} = Map.get(current.fields, key, {[], 0}),
          closed or guild_id in ids,
          do: {key, closed, ids, at}

    if changes != [] do
      memberships = MapSet.new(Kitsulan.Guilds.member_guild_ids(user_id))

      fields =
        Enum.reduce(changes, current.fields, fn {key, closed, ids, at}, fields ->
          kept = Enum.filter(ids, &(&1 != guild_id and MapSet.member?(memberships, &1)))
          next = if closed, do: [guild_id | kept], else: kept
          Map.put(fields, key, {next, max(now, at)})
        end)

      current
      |> Ecto.Changeset.change(
        fields: fields,
        version: version,
        updated_at: Kitsulan.Time.latest(current.updated_at, Kitsulan.Time.from_ms(now))
      )
      |> Repo.update!()
    end

    version
  end

  @doc "Настройки аккаунта; строки нет — по умолчанию."
  @spec user_settings(non_neg_integer()) :: UserSetting.t()
  def user_settings(user_id),
    do: Repo.get(UserSetting, user_id) || %UserSetting{user_id: user_id}

  @doc """
  С каким статусом появиться сессии, которая его не назвала (`Identify`
  без статуса): выбранный в настройках. «Невидимка» для других — «не в сети».
  """
  @spec chosen_presence(non_neg_integer()) :: Kitsulan.Presence.status()
  def chosen_presence(user_id) do
    case user_settings(user_id).fields do
      %{status: {:idle, _}} -> :idle
      %{status: {:do_not_disturb, _}} -> :do_not_disturb
      %{status: {:invisible, _}} -> :offline
      _ -> :online
    end
  end

  @doc """
  Статус-текст из настроек (Р293) и версия настроек — по ней `Kitsulan.Presence` берёт
  новейший из того, что ему говорят сессии.
  """
  @spec custom_status(UserSetting.t()) :: {CustomStatus.t() | nil, non_neg_integer()}
  def custom_status(%UserSetting{} = setting) do
    case setting.fields do
      %{custom_status: {status, _at}} -> {status, setting.version}
      _ -> {nil, setting.version}
    end
  end

  @doc """
  Изменить настройки аккаунта. `attrs`:

  * `changes` — `%{поле => значение}` из `AccountFields`; каждое поле —
    офлайн-действие по своему времени (Р23): старше последнего изменения
    этого поля — не применяется, `applied: false`;
  * `preferences` — новый блок настроек клиента или nil (не менять); пишется,
    только если `preferences_version` совпала с текущей. Не совпала —
    `{:conflict, текущие}`, не применено ничего;
  * `issued_at_ms`.

  Писателей несколько — устройства пользователя: изменение идёт под
  блокировкой строки, одновременные запросы сливаются по очереди.
  """
  @spec set_user_settings(non_neg_integer(), map()) ::
          {:ok, %{setting: UserSetting.t(), applied: boolean()}}
          | {:conflict, UserSetting.t()}
          | {:error, Kitsulan.Error.t()}
  def set_user_settings(user_id, attrs) do
    with :ok <- AccountFields.validate(attrs.changes),
         {:ok, attrs} <- own_custom_status(attrs, user_id),
         :ok <- check_preferences(attrs.preferences) do
      issued = OfflineAction.issued_at(attrs.issued_at_ms)

      case Repo.transaction(fn -> merge_locked(user_id, attrs, issued) end) do
        {:ok, {setting, applied, changed}} ->
          if changed do
            Phoenix.PubSub.broadcast(
              Kitsulan.PubSub,
              "user:#{user_id}",
              {:user_settings_changed, setting}
            )

            if Map.has_key?(attrs.changes, :default_share_voice_activity) do
              for id <- Kitsulan.Relationships.Friends.ids(user_id),
                  do: Kitsulan.Relationships.Friends.announce(id, user_id)
            end

            if Map.has_key?(attrs.changes, :profile_privacy) do
              for id <- Kitsulan.Relationships.Friends.ids(user_id) do
                Phoenix.PubSub.broadcast(
                  Kitsulan.PubSub,
                  "user:#{id}",
                  {:profile_invalidated, user_id}
                )
              end

              for guild_id <- Kitsulan.Guilds.member_guild_ids(user_id),
                  do: Kitsulan.Guilds.Server.profile_invalidated(guild_id, user_id)
            end

            Account.announce(user_id, setting.version)
          end

          {:ok, %{setting: setting, applied: applied}}

        {:error, {:conflict, current}} ->
          {:conflict, current}
      end
    end
  end

  @doc """
  Отметки главной инстанса (Ш5.4а, Р115): «видел версию» — по наибольшей,
  «Понятно» только включается. Офлайн-действие без времени: слияние не
  зависит от порядка. Изменилось — событие настроек на все устройства.
  """
  @spec ack_home(non_neg_integer(), non_neg_integer(), boolean()) :: {:ok, map()}
  def ack_home(user_id, seen_version, dismiss_welcome) do
    {:ok, {setting, changed}} =
      Repo.transaction(fn ->
        current = locked(user_id)
        {seen, _} = Map.get(current.fields, :home_seen_version, {0, 0})
        {dismissed, _} = Map.get(current.fields, :home_welcome_dismissed, {false, 0})
        marks = {max(seen, seen_version), dismissed or dismiss_welcome}

        if marks == {seen, dismissed} do
          {current, false}
        else
          now = System.os_time(:millisecond)
          {new_seen, new_dismissed} = marks

          fields =
            current.fields
            |> Map.put(:home_seen_version, {new_seen, now})
            |> Map.put(:home_welcome_dismissed, {new_dismissed, now})

          setting =
            current
            |> Ecto.Changeset.change(fields: fields, version: Account.bump!(user_id))
            |> Repo.update!()

          {setting, true}
        end
      end)

    if changed do
      Phoenix.PubSub.broadcast(
        Kitsulan.PubSub,
        "user:#{user_id}",
        {:user_settings_changed, setting}
      )

      Account.announce(user_id, setting.version)
    end

    values = AccountFields.values(setting.fields)

    {:ok,
     %{
       seen_version: Map.get(values, :home_seen_version, 0),
       welcome_dismissed: Map.get(values, :home_welcome_dismissed, false)
     }}
  end

  # Статус-текст — текст без пробелов по краям, свой эмодзи — из сообщества, где человек состоит.
  defp own_custom_status(%{changes: %{custom_status: status}} = attrs, user_id) do
    with {:ok, status} <- CustomStatus.own(status, user_id),
         do: {:ok, put_in(attrs.changes.custom_status, status)}
  end

  defp own_custom_status(attrs, _user_id), do: {:ok, attrs}

  defp check_preferences(preferences) when byte_size(preferences) > @max_preferences_bytes do
    description = "блок настроек клиента больше #{div(@max_preferences_bytes, 1024)} КиБ"

    {:error,
     Kitsulan.Error.new(:limit_exceeded, description,
       reason: :settings_too_large,
       params: %{max: @max_preferences_bytes},
       field_violations: [
         Kitsulan.Error.violation("client_preferences", description,
           reason: :too_long,
           params: %{max: @max_preferences_bytes, unit: :bytes}
         )
       ]
     )}
  end

  defp check_preferences(_preferences), do: :ok

  defp merge_locked(user_id, attrs, issued) do
    current = locked(user_id)

    with {:ok, preferences} <- merge_preferences(current, attrs) do
      {fields, applied} = merge_fields(current.fields, attrs.changes, issued)
      changed = fields != current.fields or preferences != nil

      if changed do
        setting =
          current
          |> Ecto.Changeset.change(
            Map.merge(preferences || %{}, %{
              fields: fields,
              updated_at: Kitsulan.Time.latest(current.updated_at, Kitsulan.Time.from_ms(issued)),
              version: Account.bump!(user_id)
            })
          )
          |> Repo.update!()

        {setting, applied, true}
      else
        {current, applied, false}
      end
    else
      :conflict -> Repo.rollback({:conflict, current})
    end
  end

  # Строка настроек под блокировкой; нет — создаётся.
  defp locked(user_id) do
    Repo.insert_all(UserSetting, [%{user_id: user_id}],
      on_conflict: :nothing,
      conflict_target: :user_id
    )

    Repo.one!(from s in UserSetting, where: s.user_id == ^user_id, lock: "FOR UPDATE")
  end

  defp merge_preferences(_current, %{preferences: nil}), do: {:ok, nil}

  defp merge_preferences(current, %{preferences: bytes, preferences_version: version}) do
    if version == current.preferences_version do
      {:ok,
       %{
         preferences: if(bytes == "", do: nil, else: bytes),
         preferences_version: current.preferences_version + 1
       }}
    else
      :conflict
    end
  end

  # Поле применяется, если действие не старше его последнего изменения;
  # одинаковое время — применяется: повтор той же команды безвреден.
  defp merge_fields(fields, changes, issued) do
    Enum.reduce(changes, {fields, true}, fn {name, value}, {fields, applied} ->
      case Map.get(fields, name) do
        {_value, at} when at > issued -> {fields, false}
        _ -> {Map.put(fields, name, {value, issued}), applied}
      end
    end)
  end
end
