defmodule Kitsulan.Guilds.Fanout do
  @moduledoc """
  Кому из подписанных сессий какое событие гильдии доставить. Чистая функция
  над состоянием до и после команды: процесс гильдии сам решает, что кому
  видно, и шлёт сессиям напрямую — без широковещания на всех.

  Доставки сессиям:

  * `{:guild_event, guild_id, событие}` — доменное событие как есть;
  * `{:guild_snapshot, guild_id, снимок}` — права изменились: свежий вид
    гильдии вместо точечных правок (клиент заменяет структуру целиком);
  * `{:guild_removed, guild_id}` — пользователь больше не участник.

  Новый участник узнаёт о вступлении через PubSub `user:<id>`
  (`{:joined_guild, guild_id}`): его сессии ещё не подписаны на гильдию.
  """

  alias Kitsulan.Guilds.{Snapshot, State}
  alias Kitsulan.Messages.Message

  @type delivery :: {pid(), term()}

  # Меняют права — каждой сессии свежий вид гильдии.
  @permission_events [:permissions_changed]

  @spec deliveries(State.t(), State.t(), [term()]) :: [delivery()]
  def deliveries(%State{} = old, %State{} = new, events) do
    guild_id = old.guild.id

    {permission_events, events} = Enum.split_with(events, &(&1 in @permission_events))

    point =
      for event <- events,
          {pid, user_id} <- old.sessions,
          message <- List.wrap(deliver(event, guild_id, user_id, old, new)),
          do: {pid, message}

    snapshots =
      if permission_events != [] do
        for {pid, user_id} <- new.sessions, Map.has_key?(new.members, user_id) do
          {pid, {:guild_snapshot, guild_id, Snapshot.for_user(new, user_id)}}
        end
      else
        []
      end

    point ++ snapshots
  end

  @doc "Новые участники — для оповещения их сессий через PubSub."
  @spec joined([term()]) :: [non_neg_integer()]
  def joined(events), do: for({:member_added, member, _user} <- events, do: member.user_id)

  # --- Что кому ---

  defp deliver({:member_removed, user_id}, guild_id, user_id, _old, _new),
    do: {:guild_removed, guild_id}

  defp deliver({:guild_deleted, _} = e, guild_id, _user, _old, _new),
    do: {:guild_event, guild_id, e}

  defp deliver({kind, _} = e, guild_id, _user, _old, _new)
       when kind in [
              :guild_updated,
              :role_created,
              :role_updated,
              :role_deleted,
              # Свои эмодзи (Р292) видят все участники.
              :emojis_updated,
              :stickers_updated,
              :member_updated,
              :member_removed,
              # Лобби видят все участники (Р172).
              :lobby_updated
            ],
       do: {:guild_event, guild_id, e}

  defp deliver({:member_added, _member, _user} = e, guild_id, _user_id, _old, _new),
    do: {:guild_event, guild_id, e}

  defp deliver({:channel_created, channel} = e, guild_id, user_id, _old, new) do
    if Snapshot.visible?(new, user_id, channel.id), do: {:guild_event, guild_id, e}
  end

  defp deliver({:channel_updated, channel} = e, guild_id, user_id, old, new) do
    cond do
      Snapshot.visible?(new, user_id, channel.id) ->
        {:guild_event, guild_id, e}

      Snapshot.visible?(old, user_id, channel.id) ->
        {:guild_event, guild_id, {:channel_deleted, channel.id}}

      true ->
        nil
    end
  end

  defp deliver({:channel_deleted, channel_id} = e, guild_id, user_id, old, _new) do
    if Snapshot.visible?(old, user_id, channel_id), do: {:guild_event, guild_id, e}
  end

  # Сообщение — с реакциями только самого получателя (`Reaction.me`): чужие
  # каждой сессии не копируются.
  defp deliver({kind, message, pts, people}, guild_id, user_id, _old, new)
       when kind in [:message_created, :message_updated] do
    if Snapshot.visible?(new, user_id, message.channel_id),
      do: {:guild_event, guild_id, {kind, Message.for_viewer(message, user_id), pts, people}}
  end

  # Реакции и закрепы (Р75, Р294) — всем, кто видит канал, одно и то же.
  defp deliver({kind, %{channel_id: channel_id}} = e, guild_id, user_id, _old, new)
       when kind in [:reaction_updated, :reactions_cleared, :pin_updated] do
    if Snapshot.visible?(new, user_id, channel_id), do: {:guild_event, guild_id, e}
  end

  defp deliver({:messages_deleted, channel_id, _ids, _pts} = e, guild_id, user_id, _old, new) do
    if Snapshot.visible?(new, user_id, channel_id), do: {:guild_event, guild_id, e}
  end

  # Готовое прочитанное (Р311 шаг 4) — каждому его; `nil` — сессия перечитает сама.
  defp deliver({:read_states_changed, channel_id, marks}, guild_id, user_id, _old, _new) do
    if Map.has_key?(marks, user_id),
      do: {:read_state_changed, guild_id, channel_id, Map.fetch!(marks, user_id)}
  end

  # Личная настройка — только устройствам её владельца.
  defp deliver(
         {:notification_settings_updated, user_id, setting},
         _guild_id,
         user_id,
         _old,
         _new
       ),
       do: {:notification_settings_updated, setting}

  # Версия структуры (Р86) — всем участникам: структура видна каждому.
  defp deliver({:structure_version, _version} = e, guild_id, _user_id, _old, _new),
    do: {:guild_event, guild_id, e}

  # Баны — без события клиенту: забаненный получает :guild_removed через
  # :member_removed, остальным бан не виден.
  defp deliver(_event, _guild_id, _user_id, _old, _new), do: nil
end
