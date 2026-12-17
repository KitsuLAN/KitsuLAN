defmodule Kitsulan.Settings.Commands do
  @moduledoc """
  Команды настроек над состоянием гильдии — выполняются в её процессе
  (`Kitsulan.Guilds.Server.run/2`), как команды гильдии и сообщений.

  Событие `{:notification_settings_updated, user_id, настройка}` процесс
  гильдии доставляет только сессиям этого пользователя.
  """

  import Ecto.Query

  alias Kitsulan.{Account, Error, OfflineAction, Repo}
  alias Kitsulan.Guilds.{Snapshot, State}
  alias Kitsulan.Settings.NotificationSetting

  @levels [:inherit, :all, :mentions, :none]
  @guild_only [:suppress_everyone, :suppress_roles, :hide_unread_badge, :hide_muted_channels]
  @channel_only [:collapsed]

  def set_notifications(%State{} = state, user_id, attrs) do
    channel_id = if attrs.channel_id == 0, do: nil, else: attrs.channel_id
    key = %{user_id: user_id, guild_id: state.guild.id, channel_id: channel_id}

    with :ok <- check_target(state, user_id, channel_id),
         :ok <- check_values(attrs, channel_id, state.channels[channel_id]) do
      issued = Kitsulan.Time.from_ms(OfflineAction.issued_at(attrs.issued_at_ms))
      current = Repo.one(target(key))

      if current && Kitsulan.Time.after?(current.updated_at, issued) do
        {:ok, %{setting: current, applied: false}, state, []}
      else
        # Строка потока аккаунта (Р87): версия — в той же транзакции.
        {:ok, setting, version} =
          Account.change(user_id, fn version ->
            {:ok, save!(current, key, Map.put(values(attrs, issued, current), :version, version))}
          end)

        state = if channel_id, do: state, else: put_filter(state, user_id, setting)

        {:ok, %{setting: setting, applied: true}, state,
         [
           {:notification_settings_updated, user_id, setting},
           {:account_version, user_id, version}
         ]}
      end
    end
  end

  # Гильдия и канал — только свои и видимые; чужое неотличимо от несуществующего.
  defp check_target(state, user_id, channel_id) do
    cond do
      not Map.has_key?(state.members, user_id) ->
        {:error, Error.new(:not_found, "гильдия не найдена")}

      channel_id != nil and not Snapshot.visible?(state, user_id, channel_id) ->
        {:error, Error.new(:not_found, "канал не найден")}

      true ->
        :ok
    end
  end

  defp check_values(attrs, channel_id, channel) do
    cond do
      attrs.level not in @levels ->
        {:error, Error.invalid("level", "неизвестный уровень уведомлений")}

      Map.get(attrs, :unread_badges, :legacy) not in [:legacy | @levels] ->
        {:error, Error.invalid("unread_badges", "неизвестный уровень индикатора")}

      Map.get(attrs, :hide_new_posts) == true and
          not match?(%{kind: kind} when kind in [:forum, :media], channel) ->
        {:error, Error.invalid("hide_new_posts", "только для форума или медиаканала")}

      attrs.muted_until_ms < 0 ->
        {:error, Error.invalid("muted_until_ms", "время не может быть отрицательным")}

      channel_id != nil and Enum.any?(@guild_only, &Map.fetch!(attrs, &1)) ->
        field = Enum.find(@guild_only, &Map.fetch!(attrs, &1))
        {:error, Error.invalid(to_string(field), "только для гильдии целиком")}

      channel_id == nil and Enum.any?(@channel_only, &Map.fetch!(attrs, &1)) ->
        field = Enum.find(@channel_only, &Map.fetch!(attrs, &1))
        {:error, Error.invalid(to_string(field), "только для канала")}

      true ->
        :ok
    end
  end

  defp target(%{channel_id: nil} = key) do
    from s in NotificationSetting,
      where: s.user_id == ^key.user_id and s.guild_id == ^key.guild_id and is_nil(s.channel_id)
  end

  defp target(key) do
    from s in NotificationSetting,
      where:
        s.user_id == ^key.user_id and s.guild_id == ^key.guild_id and
          s.channel_id == ^key.channel_id
  end

  defp values(attrs, issued, current) do
    badges = Kitsulan.Settings.badge_level(attrs, current)

    attrs
    |> Map.take([:level, :muted | @guild_only ++ @channel_only])
    |> Map.merge(
      if is_boolean(attrs[:hide_new_posts]), do: Map.take(attrs, [:hide_new_posts]), else: %{}
    )
    |> Map.put(:unread_badges, badges)
    |> Map.put(:hide_unread_badge, attrs.channel_id == 0 and badges == :mentions)
    |> Map.put(:muted_until, Kitsulan.Time.from_ms(attrs.muted_until_ms))
    |> Map.put(:updated_at, issued)
  end

  # Строка остаётся и тогда, когда всё вернули по умолчанию: она хранит время
  # последнего изменения, иначе запоздавшее офлайн-действие применилось бы.
  # Писатель строк гильдии один — её процесс, поэтому без upsert.
  defp save!(nil, key, values),
    do: Repo.insert!(struct(NotificationSetting, Map.merge(key, values)))

  defp save!(current, key, values) do
    Repo.update_all(target(key), set: Map.to_list(values))
    struct(current, values)
  end

  defp put_filter(state, user_id, setting) do
    State.put_mention_filter(state, user_id, %{
      everyone: setting.suppress_everyone,
      roles: setting.suppress_roles
    })
  end
end
