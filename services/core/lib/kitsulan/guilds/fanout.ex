defmodule Kitsulan.Guilds.Fanout do
  @moduledoc """
  Кому из подписанных сессий какое событие гильдии доставить. Чистая функция
  над состоянием до и после команды: процесс гильдии сам решает, что кому
  видно, и шлёт сессиям напрямую — без широковещания на всех.

  Доставки сессиям:

  * `{:guild_event, guild_id, событие}` — доменное событие как есть;
  * `{:guild_snapshot, guild_id, снимок}` — свежий вид гильдии целиком (клиент
    заменяет структуру): запасной путь смены прав, когда разница видимого велика;
  * `{:guild_removed, guild_id}` — пользователь больше не участник.

  Новый участник узнаёт о вступлении через PubSub `user:<id>`
  (`{:joined_guild, guild_id}`): его сессии ещё не подписаны на гильдию.

  Ветки (Р360): события ветки и сообщений в ней — её участникам и сессиям, подписанным на ветки
  сообщества (`State.thread_subs`), если ветка им видна, как у Fluxer. Ветка уходит сессии уже глазами
  получателя (`Kitsulan.Threads.view/2`). Создание поста также обновляет непрочитанное
  у всех, кому виден форум.
  """

  alias Kitsulan.Guilds.{Permissions, Snapshot, State}
  alias Kitsulan.Messages.Message
  alias Kitsulan.Threads
  alias Kitsulan.Threads.Thread

  @type delivery :: {pid(), term()}

  # Меняют права — каждой сессии разница видимого (Р361).
  @permission_events [:permissions_changed]
  # Каналов, ставших видимыми или скрытыми, больше этого — свежий снимок дешевле разницы.
  @visibility_limit 100

  @spec deliveries(State.t(), State.t(), [term()]) :: [delivery()]
  def deliveries(%State{} = old, %State{} = new, events) do
    guild_id = old.guild.id

    {permission_events, events} = Enum.split_with(events, &(&1 in @permission_events))

    point =
      for event <- events,
          {pid, user_id} <- old.sessions,
          message <- List.wrap(deliver_to(event, guild_id, pid, user_id, old, new)),
          do: {pid, message}

    visibility =
      if permission_events != [] do
        touched = touched_channels(events)

        for {pid, user_id} <- new.sessions,
            Map.has_key?(new.members, user_id),
            message <- visibility(old, new, user_id, touched),
            do: {pid, message}
      else
        []
      end

    point ++ visibility ++ thread_syncs(new, permission_events)
  end

  # --- Смена прав (Р361): разница видимого ---

  # Каналы, о которых событие пачки уже скажет само (`deliver/5` — и о появлении, и о пропаже).
  defp touched_channels(events) do
    for event <- events, id = touched_channel(event), id != nil, into: MapSet.new(), do: id
  end

  defp touched_channel({kind, %{id: id}}) when kind in [:channel_created, :channel_updated],
    do: id

  defp touched_channel({:channel_deleted, id}), do: id
  defp touched_channel(_event), do: nil

  # Каналы, ставшие видимыми, — «канал создан» с головой потока, голосом и своими ветками; скрытые —
  # «канал удалён», уход из голоса и его ветки. Велика разница или человек — новый участник — свежий снимок.
  defp visibility(old, new, user_id, touched) do
    guild_id = new.guild.id

    if Map.has_key?(old.members, user_id) do
      before = visible_channels(old, user_id)
      now = visible_channels(new, user_id)
      shown = MapSet.difference(now, before)
      hidden = MapSet.difference(before, now)

      cond do
        MapSet.size(shown) == 0 and MapSet.size(hidden) == 0 ->
          []

        MapSet.size(shown) + MapSet.size(hidden) > @visibility_limit ->
          [{:guild_snapshot, guild_id, Snapshot.for_user(new, user_id)}]

        true ->
          hidden_messages(old, user_id, hidden, touched) ++
            shown_messages(new, user_id, shown, touched)
      end
    else
      [{:guild_snapshot, guild_id, Snapshot.for_user(new, user_id)}]
    end
  end

  defp visible_channels(state, user_id) do
    for {id, _channel} <- state.channels,
        Snapshot.visible?(state, user_id, id),
        into: MapSet.new(),
        do: id
  end

  defp hidden_messages(old, user_id, hidden, touched) do
    guild_id = old.guild.id

    channels =
      for id <- hidden, id not in touched, do: {:guild_event, guild_id, {:channel_deleted, id}}

    voice =
      for view <- Kitsulan.Guilds.Voice.states_for(old, user_id),
          view.channel_id in hidden,
          do: {:voice_state, %{view | channel_id: 0, user: nil, member: nil}}

    threads =
      for {_id, thread} <- old.threads,
          thread.parent_id in hidden,
          Thread.member?(thread, user_id),
          do: {:guild_event, guild_id, {:thread_deleted, thread}}

    threads ++ voice ++ channels
  end

  # Категории — раньше своих каналов.
  defp shown_messages(new, user_id, shown, touched) do
    guild_id = new.guild.id

    channels =
      for id <- shown,
          id not in touched,
          channel = new.channels[id],
          do: channel

    channels =
      channels
      |> Enum.sort_by(&{&1.kind != :category, &1.position})
      |> Enum.map(&{:guild_event, guild_id, {:channel_shown, &1}})

    voice =
      for view <- Kitsulan.Guilds.Voice.states_for(new, user_id),
          view.channel_id in shown,
          do: {:voice_state, view}

    joined =
      for {_id, thread} <- new.threads,
          thread.parent_id in shown,
          Thread.member?(thread, user_id),
          do: thread

    threads =
      for thread <- Threads.with_counts(joined),
          do: {:guild_event, guild_id, {:thread_created, Threads.view(thread, user_id), false}}

    channels ++ voice ++ threads
  end

  # Права изменились — подписанным на ветки сессиям весь их список заново (Р360): видимые ветки могли
  # смениться.
  defp thread_syncs(_new, []), do: []

  defp thread_syncs(%State{thread_subs: subs}, _events) when map_size(subs) == 0, do: []

  defp thread_syncs(%State{} = new, _events) do
    counted = Threads.with_counts(Map.values(new.threads))

    for {pid, user_id} <- new.sessions,
        Map.has_key?(new.members, user_id),
        subscribed?(new, pid) do
      {pid,
       {:thread_ephemeral, new.guild.id,
        {:thread_list_sync, Threads.visible(new, counted, user_id)}}}
    end
  end

  @doc "Новые участники — для оповещения их сессий через PubSub."
  @spec joined([term()]) :: [non_neg_integer()]
  def joined(events), do: for({:member_added, member, _user} <- events, do: member.user_id)

  @doc """
  Получает ли сессия `pid` пользователя `user_id` события канала или ветки `channel_id`: у канала —
  всегда (видимость проверяет вызывающий), у ветки — участник или сессия подписана на ветки.
  """
  @spec thread_gate(State.t(), pid(), non_neg_integer(), non_neg_integer()) :: boolean()
  def thread_gate(%State{} = state, pid, user_id, channel_id) do
    case Map.fetch(state.threads, channel_id) do
      :error -> true
      {:ok, thread} -> Thread.member?(thread, user_id) or subscribed?(state, pid)
    end
  end

  @doc "Подписана ли сессия на все видимые активные ветки сообщества (`SubscribeThreads.active`)."
  @spec subscribed?(State.t(), pid()) :: boolean()
  def subscribed?(%State{} = state, pid),
    do: match?(%{active: true}, Map.get(state.thread_subs, pid))

  # --- Ветки (Р360) ---

  defp deliver_to({:thread_created, thread}, guild_id, pid, user_id, _old, new) do
    post? = match?(%{kind: kind} when kind in [:forum, :media], new.channels[thread.parent_id])

    if (post? and Snapshot.visible?(new, user_id, thread.id)) or
         thread_recipient?(new, pid, user_id, thread),
       do: {:guild_event, guild_id, {:thread_created, Threads.view(thread, user_id), true}}
  end

  defp deliver_to({:thread_joined, thread, user_id}, guild_id, _pid, user_id, _old, new) do
    if Snapshot.visible?(new, user_id, thread.id),
      do: {:guild_event, guild_id, {:thread_created, Threads.view(thread, user_id), false}}
  end

  defp deliver_to({:thread_joined, _thread, _other}, _guild_id, _pid, _user_id, _old, _new),
    do: nil

  # Ветка — из события: архивной в памяти процесса уже нет, а получатели — и до, и после.
  defp deliver_to({:thread_updated, thread}, guild_id, pid, user_id, old, new) do
    before = Map.get(old.threads, thread.id)

    cond do
      thread_recipient?(new, pid, user_id, thread) ->
        {:guild_event, guild_id, {:thread_updated, Threads.view(thread, user_id)}}

      before != nil and thread_recipient?(old, pid, user_id, before) ->
        {:guild_event, guild_id, {:thread_deleted, thread}}

      true ->
        nil
    end
  end

  # Ветку удалили — всем, кому она была видна.
  defp deliver_to({:thread_removed, thread}, guild_id, _pid, user_id, old, _new) do
    if Permissions.has?(Permissions.in_thread(old, user_id, thread), :view_channel),
      do: {:guild_event, guild_id, {:thread_deleted, thread}}
  end

  defp deliver_to({:thread_gone, thread, user_id}, guild_id, _pid, user_id, _old, _new),
    do: {:guild_event, guild_id, {:thread_deleted, thread}}

  defp deliver_to({:thread_gone, _thread, _other}, _guild_id, _pid, _user_id, _old, _new),
    do: nil

  defp deliver_to(
         {:thread_member_updated, thread, user_id, member},
         guild_id,
         _pid,
         user_id,
         _,
         _
       ),
       do: {:guild_event, guild_id, {:thread_member_updated, thread.id, user_id, member}}

  defp deliver_to({:thread_member_updated, _, _, _}, _guild_id, _pid, _user_id, _old, _new),
    do: nil

  defp deliver_to(
         {:thread_members_updated, thread, added, removed},
         guild_id,
         pid,
         user_id,
         _,
         new
       ) do
    involved =
      user_id in removed or Enum.any?(added, fn {member, _, _} -> member.user_id == user_id end)

    if involved or thread_recipient?(new, pid, user_id, thread),
      do:
        {:guild_event, guild_id,
         {:thread_members_updated, thread.id, map_size(thread.members), added, removed}}
  end

  # Сообщения, реакции, закрепы и удаления в ветке — участникам и подписанным сессиям.
  defp deliver_to({kind, %{channel_id: channel_id}} = e, guild_id, pid, user_id, old, new)
       when kind in [:reaction_updated, :reactions_cleared, :pin_updated] do
    if thread_gate(new, pid, user_id, channel_id), do: deliver(e, guild_id, user_id, old, new)
  end

  defp deliver_to({kind, message, _pts, _people} = e, guild_id, pid, user_id, old, new)
       when kind in [:message_created, :message_updated] do
    if thread_gate(new, pid, user_id, message.channel_id),
      do: deliver(e, guild_id, user_id, old, new)
  end

  defp deliver_to(
         {:messages_deleted, channel_id, _ids, _pts} = e,
         guild_id,
         pid,
         user_id,
         old,
         new
       ) do
    if thread_gate(new, pid, user_id, channel_id), do: deliver(e, guild_id, user_id, old, new)
  end

  defp deliver_to(event, guild_id, _pid, user_id, old, new),
    do: deliver(event, guild_id, user_id, old, new)

  # Ветку получает тот, кому она видна, — участник или подписанная сессия.
  defp thread_recipient?(state, pid, user_id, thread) do
    Permissions.has?(Permissions.in_thread(state, user_id, thread), :view_channel) and
      (Thread.member?(thread, user_id) or subscribed?(state, pid))
  end

  # --- Что кому ---

  defp deliver({:member_removed, user_id}, guild_id, user_id, _old, _new),
    do: {:guild_removed, guild_id}

  defp deliver({:guild_deleted, _} = e, guild_id, _user, _old, _new),
    do: {:guild_event, guild_id, e}

  # Запрет личных сообщений (Р364): сессия пересчитает `can_send` личных каналов.
  defp deliver(:direct_rules_changed = e, guild_id, _user, _old, _new),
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
      Snapshot.visible?(new, user_id, channel.id) and Snapshot.visible?(old, user_id, channel.id) ->
        {:guild_event, guild_id, e}

      # Стал виден (Р361) — для клиента он новый.
      Snapshot.visible?(new, user_id, channel.id) ->
        {:guild_event, guild_id, {:channel_shown, channel}}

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
    if Snapshot.visible?(new, user_id, message.channel_id) do
      first = Kitsulan.Messages.History.live_floor(new, user_id, message.channel_id)

      if message.id >= first do
        visible = Kitsulan.Messages.History.redact(message, first)

        people =
          if visible.reply_to_id != message.reply_to_id do
            ids = Kitsulan.Messages.Store.user_ids([visible], %{})

            %{
              people
              | replies: %{},
                users: Enum.filter(people.users, &(&1.id in ids)),
                members: Enum.filter(people.members, &(&1.user_id in ids))
            }
          else
            people
          end

        {:guild_event, guild_id, {kind, Message.for_viewer(visible, user_id), pts, people}}
      end
    end
  end

  # Реакции и закрепы (Р75, Р294) — всем, кто видит канал, одно и то же.
  defp deliver({kind, %{channel_id: channel_id}} = e, guild_id, user_id, _old, new)
       when kind in [:reaction_updated, :reactions_cleared, :pin_updated] do
    if Snapshot.visible?(new, user_id, channel_id) and
         elem(e, 1).message_id >= Kitsulan.Messages.History.live_floor(new, user_id, channel_id),
       do: {:guild_event, guild_id, e}
  end

  defp deliver({:messages_deleted, channel_id, ids, pts}, guild_id, user_id, _old, new) do
    if Snapshot.visible?(new, user_id, channel_id) do
      first = Kitsulan.Messages.History.live_floor(new, user_id, channel_id)
      visible = Enum.filter(ids, &(&1 >= first))

      if visible != [],
        do: {:guild_event, guild_id, {:messages_deleted, channel_id, visible, pts}}
    end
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
