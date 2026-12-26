defmodule Kitsulan.Guilds.Server do
  @moduledoc """
  Процесс гильдии — единственный писатель её данных (docs/REWORK_PLAN.md
  § 5.1). Держит `Kitsulan.Guilds.State` и применяет команды по одной, так
  что гонок по позициям, использованиям инвайтов и правам нет.

  Команда — функция над состоянием, переданная данными `{модуль, функция, аргументы}`
  (`Kitsulan.Command`, Р343): состояние — первым аргументом, ответ —

      {:ok, ответ, новое_состояние, события}
      | {:stop, ответ, события}      # гильдия удалена
      | {:error, %Kitsulan.Error{}}

  Данными, а не замыканием: в кластере ядра команда уходит на узел-владелец, а при обновлении по одной
  копии — на узел другой версии.

  После успешной записи события адресно уходят подписанным сессиям шлюза —
  тем, кому они видны (`Kitsulan.Guilds.Fanout`).

  Процесс запускается при первом обращении и останавливается после
  30 минут без вызовов, если на гильдию не подписана ни одна сессия.
  Если команда упала, процесс отвечает INTERNAL и
  перечитывает состояние из базы: запись в базу атомарна, а память могла
  отстать от неё.

  В кластере ядра (Р342) процесс живёт на узле-владельце сообщества (`Kitsulan.Cluster.owner/1`):
  обращение с другого узла находит или запускает его там (`:erpc`), дальше вызовы идут прямо в
  процесс. Состав кластера сменился и узел больше не владелец — процесс уходит (`:handoff`), сессии
  переподписываются уже к новому. Владелец недоступен — процесс запускается здесь: короткое
  пересечение двух процессов безопасно, порядок записей потока держит база (Р311).
  """

  use GenServer, restart: :transient

  require Logger

  alias Kitsulan.{Account, Error, Repo}
  alias Kitsulan.Guilds.{AuditTrail, Fanout, MemberList, Permissions, Snapshot, State, Voice}
  alias Kitsulan.Presence

  @registry Kitsulan.Guilds.Registry
  @supervisor Kitsulan.Guilds.Supervisor
  @idle_ms 30 * 60_000
  @typing_ttl_ms 8_000
  @max_watched 200
  # Списков участников веток на сессию — как у Fluxer.
  @max_thread_lists 10
  @list_restart_ms 1_000

  def start_link(guild_id), do: GenServer.start_link(__MODULE__, guild_id, name: via(guild_id))

  @doc "Применяет команду к гильдии. Гильдии нет — NOT_FOUND."
  @spec run(non_neg_integer(), Kitsulan.Command.t()) :: {:ok, term()} | {:error, Error.t()}
  def run(guild_id, command) do
    case ensure_started(guild_id) do
      {:ok, pid} -> call(pid, guild_id, command)
      :not_found -> {:error, Error.new(:not_found, "гильдия не найдена")}
    end
  end

  @doc """
  Команда структуры — сообщество, каналы, роли, права каналов (Р86): её
  запись и подъём версии сообщества — одна транзакция; за событиями
  изменения сессии получают `{:structure_version, версия}`. Отказ
  откатывает всё; без событий версия не растёт.
  """
  def run_structure(guild_id, command), do: run(guild_id, {__MODULE__, :structured, [command]})

  @doc false
  # Команда структуры в транзакции с подъёмом версии — тоже данными (`Kitsulan.Command`, Р343).
  def structured(state, command) do
    Repo.transaction(fn ->
      case Kitsulan.Command.apply(command, state) do
        {:ok, _reply, _state, []} = unchanged ->
          unchanged

        {:ok, reply, new_state, events} ->
          new_state = State.bump_version!(new_state)
          {:ok, reply, new_state, events ++ [{:structure_version, new_state.guild.version}]}

        {:error, _} = error ->
          Repo.rollback(error)
      end
    end)
    |> case do
      {:ok, result} -> result
      {:error, error} -> error
    end
  end

  defp call(pid, guild_id, command) do
    GenServer.call(pid, {:run, command})
  catch
    # Процесс как раз остановился по простою — запустим заново.
    :exit, {reason, _} when reason in [:noproc, :normal] -> run(guild_id, command)
  end

  # Процесс сообщества — на узле-владельце (Р342): найти или запустить там.
  defp ensure_started(guild_id),
    do:
      Kitsulan.Cluster.Places.at_owner({:guild, guild_id}, __MODULE__, :ensure_local, [guild_id])

  @doc false
  def ensure_local(guild_id) do
    case Registry.lookup(@registry, guild_id) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        case DynamicSupervisor.start_child(@supervisor, {__MODULE__, guild_id}) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          :ignore -> :not_found
        end
    end
  end

  # Запущенный процесс сообщества — на узле-владельце; не запущен — `:none`.
  defp running(guild_id),
    do:
      Kitsulan.Cluster.Places.at_owner({:guild, guild_id}, __MODULE__, :running_local, [guild_id])

  @doc false
  def running_local(guild_id) do
    case Registry.lookup(@registry, guild_id) do
      [{pid, _}] -> {:ok, pid}
      [] -> :none
    end
  end

  defp via(guild_id), do: {:via, Registry, {@registry, guild_id}}

  @doc """
  Присутствие участника изменилось (`t:Kitsulan.Presence.t/0`). Гильдия не запущена — некому
  слать.
  """
  def presence(guild_id, user_id, presence),
    do: cast_running(guild_id, {:presence, user_id, presence})

  @doc "Профиль участника изменился (`Kitsulan.Profiles`): всем подписанным сессиям."
  def profile_invalidated(guild_id, id), do: cast_running(guild_id, {:profile_invalidated, id})

  def user_updated(guild_id, user), do: cast_running(guild_id, {:user_updated, user})

  @doc "«Печатает…» в канале — от сессии участника."
  def typing(guild_id, user_id, channel_id),
    do: cast_running(guild_id, {:typing, user_id, channel_id})

  @doc "За чьим присутствием следит сессия (WatchPresence); пустой список — перестать."
  def watch(guild_id, session, user_ids), do: cast_running(guild_id, {:watch, session, user_ids})

  @doc """
  Подписка сессии на список участников канала (`SubscribeMemberList`, Р76):
  новая заменяет прежнюю, пустые `ranges` — отписка. `reset?` — клиент
  мог пропустить обновления, прислать все диапазоны заново. `row_ops` — сессия
  понимает построчные изменения (Р372).
  """
  def subscribe_member_list(guild_id, session, channel_id, ranges, reset?, row_ops \\ false),
    do: cast_running(guild_id, {:member_list, session, channel_id, ranges, reset?, row_ops})

  @doc """
  Подписка сессии на ветки сообщества (`SubscribeThreads`, Р360): `active` — все видимые активные ветки
  (ответ — `{:thread_ephemeral, guild_id, {:thread_list_sync, ветки}}`), `list_ids` — до 10 веток, чьи
  списки участников нужны (ответ и изменения — `{:thread_member_list, …}`). Новая заменяет прежнюю.
  """
  def subscribe_threads(guild_id, session, active, list_ids),
    do: cast_running(guild_id, {:threads, session, active, list_ids})

  # --- Голос (Ш7, `Kitsulan.Guilds.Voice`) ---

  @doc """
  Кадр `UpdateVoiceState` от сессии участника. Ответ — `{:server, сведения}`, `:updated` или
  отказ (`Kitsulan.Guilds.Voice.update/4`).
  """
  def voice_update(guild_id, session, user_id, frame) do
    case ensure_started(guild_id) do
      {:ok, pid} -> GenServer.call(pid, {:voice_update, session, user_id, frame})
      :not_found -> {:error, :permission_denied}
    end
  catch
    :exit, {reason, _} when reason in [:noproc, :normal] ->
      voice_update(guild_id, session, user_id, frame)
  end

  @doc "Кто в голосе в каналах, видимых участнику, — для сессии после `Resume`."
  def voice_states(guild_id, user_id) do
    case running(guild_id) do
      {:ok, pid} -> GenServer.call(pid, {:voice_states, user_id})
      :none -> []
    end
  catch
    :exit, _ -> []
  end

  @doc """
  Событие голоса от LiveKit, сверки или другого сообщества (`Kitsulan.Voice`): процесс
  запускается, если не запущен, — после перезапуска ядра звонки восстанавливает он. Сообщества нет
  — `:not_found`.
  """
  @spec voice_event(non_neg_integer(), term()) :: :ok | :not_found
  def voice_event(guild_id, event) do
    case ensure_started(guild_id) do
      {:ok, pid} -> GenServer.cast(pid, {:voice_event, event})
      :not_found -> :not_found
    end
  end

  defp cast_running(guild_id, message) do
    case running(guild_id) do
      {:ok, pid} -> GenServer.cast(pid, message)
      :none -> :ok
    end
  end

  @impl true
  def init(guild_id) do
    case State.load(guild_id) do
      {:ok, state} ->
        Kitsulan.Messages.Store.catch_up_guild(guild_id)
        {:ok, %{state | online: online(state)}, @idle_ms}

      :not_found ->
        :ignore
    end
  end

  @doc """
  Подписывает сессию шлюза участника на гильдию и тем же вызовом отдаёт
  снимок гильдии для него: событий между снимком и подпиской не теряется.
  Процесс гильдии следит за сессией (`monitor`) и забывает её, когда та
  завершается. Не участник — NOT_FOUND.
  """
  @spec subscribe(non_neg_integer(), pid(), non_neg_integer()) ::
          {:ok, pid(), Kitsulan.Guilds.Snapshot.t()} | {:error, Error.t()}
  def subscribe(guild_id, session, user_id) do
    case ensure_started(guild_id) do
      {:ok, pid} -> GenServer.call(pid, {:subscribe, session, user_id})
      :not_found -> {:error, Error.new(:not_found, "гильдия не найдена")}
    end
  catch
    :exit, {reason, _} when reason in [:noproc, :normal] -> subscribe(guild_id, session, user_id)
  end

  @impl true
  def handle_call({:subscribe, session, user_id}, _from, %State{} = state) do
    if Map.has_key?(state.members, user_id) do
      unless Map.has_key?(state.sessions, session), do: Process.monitor(session)
      state = put_in(state.sessions[session], user_id)
      {:reply, {:ok, self(), Snapshot.for_user(state, user_id)}, state, @idle_ms}
    else
      {:reply, {:error, Error.new(:not_found, "гильдия не найдена")}, state, @idle_ms}
    end
  end

  def handle_call({:voice_update, session, user_id, frame}, _from, %State{} = state) do
    if Map.get(state.sessions, session) == user_id do
      {reply, state} = Voice.update(state, session, user_id, frame)
      {:reply, reply, state, @idle_ms}
    else
      {:reply, {:error, :permission_denied}, state, @idle_ms}
    end
  end

  def handle_call({:voice_states, user_id}, _from, %State{} = state),
    do: {:reply, Voice.states_for(state, user_id), state, @idle_ms}

  # Чтение и временный чат не меняют права, постоянную историю и подписки.
  def handle_call(
        {:run, {Kitsulan.Guilds.Broadcast, :run, [actor, %{action: action} = r]}},
        _from,
        state
      )
      when action in [:BROADCAST_ACTION_VIEW, :BROADCAST_ACTION_JOIN_CHAT, :BROADCAST_ACTION_POST] do
    case Kitsulan.Guilds.Broadcast.run(state, actor, r) do
      {:ok, reply, next, []} -> {:reply, {:ok, reply}, next, @idle_ms}
      {:error, _} = error -> {:reply, error, state, @idle_ms}
    end
  end

  def handle_call({:run, command}, _from, %State{} = state) do
    case apply_command(command, state) do
      {:ok, reply, %State{} = new_state, events} ->
        {:reply, {:ok, reply}, dispatch(state, new_state, events), @idle_ms}

      {:stop, reply, events} ->
        dispatch(state, state, events)
        {:stop, :normal, {:ok, reply}, state}

      {:error, %Error{}} = error ->
        {:reply, error, state, @idle_ms}
    end
  rescue
    exception ->
      Logger.error(Exception.format(:error, exception, __STACKTRACE__))

      case State.load(state.guild.id) do
        {:ok, fresh} ->
          # Состояние времени работы — не из базы, его сохранить.
          fresh = %{
            fresh
            | sessions: state.sessions,
              online: state.online,
              watchers: state.watchers,
              member_lists: state.member_lists,
              lists: state.lists,
              voice: state.voice
          }

          {:reply, {:error, Error.new(:internal, "команда гильдии упала")},
           sync_member_lists(state, fresh, []), @idle_ms}

        :not_found ->
          {:stop, :normal, {:error, Error.new(:not_found, "гильдия не найдена")}, state}
      end
  end

  # --- Присутствие, «печатает…», наблюдение (мимолётное, Р21) ---

  @impl true
  def handle_cast({:presence, user_id, {status, _mobile, _custom} = presence}, %State{} = state) do
    if Map.has_key?(state.members, user_id) do
      online =
        if status == :offline,
          do: MapSet.delete(state.online, user_id),
          else: MapSet.put(state.online, user_id)

      full? = map_size(state.members) <= Kitsulan.Instance.presence_full_guild_limit()

      for {pid, viewer} <- state.sessions,
          viewer != user_id,
          full? or MapSet.member?(Map.get(state.watchers, pid, MapSet.new()), user_id),
          do: send(pid, {:presence, user_id, status})

      # Списки участников — всегда: в большой гильдии статус доходит до
      # клиента их строками.
      for {_id, list} <- state.lists, do: MemberList.presence(list.pid, user_id, presence)

      state = schedule_counts(%{state | online: online})

      # Временный участник (паритет 2.2) ушёл из сети — участие удаляется.
      state =
        if status == :offline and state.members[user_id].temporary,
          do: run_inside(state, {Kitsulan.Guilds.Commands, :remove_temporary, [user_id]}),
          else: state

      {:noreply, state, @idle_ms}
    else
      {:noreply, state, @idle_ms}
    end
  end

  def handle_cast({:profile_invalidated, id}, state) do
    if Map.has_key?(state.members, id) do
      for {pid, viewer} <- state.sessions, viewer != id, do: send(pid, {:profile_invalidated, id})
    end

    {:noreply, state, @idle_ms}
  end

  def handle_cast({:user_updated, user}, %State{} = state) do
    if Map.has_key?(state.members, user.id) do
      for {pid, _viewer} <- state.sessions, do: send(pid, {:user_updated, user})
      for {_id, list} <- state.lists, do: MemberList.user_updated(list.pid, user)
    end

    {:noreply, state, @idle_ms}
  end

  def handle_cast({:typing, user_id, channel_id}, %State{} = state) do
    now = System.monotonic_time(:millisecond)
    key = {user_id, channel_id}
    mask = Permissions.in_channel(state, user_id, channel_id)

    cond do
      not Permissions.has?(mask, :send_messages) ->
        {:noreply, state, @idle_ms}

      # Повтор чаще половины срока — отбросить (transport.md § 2.6).
      match?({:ok, at} when now - at < div(@typing_ttl_ms, 2), Map.fetch(state.typing, key)) ->
        {:noreply, state, @idle_ms}

      true ->
        for {pid, viewer} <- state.sessions,
            viewer != user_id,
            Snapshot.visible?(state, viewer, channel_id),
            Fanout.thread_gate(state, pid, viewer, channel_id),
            do: send(pid, {:typing, state.guild.id, channel_id, user_id, @typing_ttl_ms})

        typing =
          state.typing
          |> Map.reject(fn {_k, at} -> now - at > @typing_ttl_ms end)
          |> Map.put(key, now)

        {:noreply, %{state | typing: typing}, @idle_ms}
    end
  end

  def handle_cast({:voice_event, event}, %State{} = state),
    do: {:noreply, Voice.event(state, event), @idle_ms}

  def handle_cast({:watch, session, user_ids}, %State{} = state) do
    if Map.has_key?(state.sessions, session) do
      watched = user_ids |> Enum.take(@max_watched) |> MapSet.new()

      # Сразу — текущий статус наблюдаемых.
      for user_id <- watched,
          Map.has_key?(state.members, user_id),
          do: send(session, {:presence, user_id, Presence.status(user_id)})

      {:noreply, %{state | watchers: Map.put(state.watchers, session, watched)}, @idle_ms}
    else
      {:noreply, state, @idle_ms}
    end
  end

  def handle_cast({:member_list, session, channel_id, ranges, reset?, row_ops}, %State{} = state) do
    state =
      case Map.fetch(state.sessions, session) do
        {:ok, user_id} ->
          if ranges != [] and list_visible?(state, user_id, channel_id),
            do: route_member_list(state, session, channel_id, ranges, reset?, row_ops),
            else: drop_member_list(state, session)

        :error ->
          state
      end

    {:noreply, state, @idle_ms}
  end

  def handle_cast({:threads, session, active, list_ids}, %State{} = state) do
    state =
      case Map.fetch(state.sessions, session) do
        {:ok, user_id} -> subscribe_threads(state, session, user_id, active, list_ids)
        :error -> state
      end

    {:noreply, state, @idle_ms}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, reason}, state) do
    case Enum.find(state.lists, fn {_id, list} -> list.ref == ref end) do
      {list_id, _} -> {:noreply, list_down(state, list_id, reason), @idle_ms}
      nil -> {:noreply, session_down(state, pid), @idle_ms}
    end
  end

  # Список без подписчиков постоял — остановить.
  # Узел больше не владелец сообщества (Р342, `Kitsulan.Cluster.Handoff`): уйти после текущей команды —
  # сессии переподпишутся к процессу на новом владельце.
  def handle_info({:broadcast_timeout, channel, id, deadline}, state) do
    {:noreply, Kitsulan.Guilds.Broadcast.timeout(state, channel, id, deadline), @idle_ms}
  end

  def handle_info(:handoff, state), do: {:stop, :normal, state}

  # Состав сменился, а сообщество осталось здесь (Р343): голосовые подключения — владельцам учёта.
  def handle_info(:reclaim, state), do: {:noreply, Voice.reclaim(state)}

  def handle_info({:member_list_idle, list_id}, state) do
    state =
      case Map.fetch(state.lists, list_id) do
        {:ok, list} ->
          if routed?(state, list_id) do
            state
          else
            Process.demonitor(list.ref, [:flush])
            MemberList.stop(list.pid)
            %{state | lists: Map.delete(state.lists, list_id)}
          end

        :error ->
          state
      end

    {:noreply, state, @idle_ms}
  end

  # Упавший список — заново, с подписками его сессий.
  def handle_info({:member_list_restart, list_id}, state) do
    routes =
      for {session, %{list_id: ^list_id} = route} <- state.member_lists, do: {session, route}

    state =
      Enum.reduce(routes, state, fn {session, route}, state ->
        route_member_list(state, session, route.channel_id, route.ranges, true, route.row_ops)
      end)

    {:noreply, state, @idle_ms}
  end

  # Счётчики — не чаще раза в интервал и только если изменились.
  def handle_info(:flush_counts, %State{} = state) do
    counts = {map_size(state.members), MapSet.size(state.online)}

    if counts != state.counts_sent do
      {members, online} = counts

      for {pid, _} <- state.sessions,
          do: send(pid, {:guild_counts, state.guild.id, members, online})
    end

    {:noreply, %{state | counts_sent: counts, counts_timer: nil}, @idle_ms}
  end

  # Ждущее подтверждения голосовое подключение так и не дошло до LiveKit.
  def handle_info({:voice_expire, connection_id}, state),
    do: {:noreply, Voice.event(state, {:expire, connection_id}), @idle_ms}

  # Простой: без подписанных сессий и без голоса процесс не нужен. Голос держит процесс и без
  # сессий: шлюз у людей мог оборваться, а звонок идёт.
  def handle_info(:timeout, %State{sessions: sessions, voice: voice} = state) do
    if map_size(sessions) == 0 and Kitsulan.Voice.Connections.empty?(voice),
      do: {:stop, :normal, state},
      else: {:noreply, state, @idle_ms}
  end

  defp session_down(state, session) do
    state = drop_member_list(state, session)

    %{
      state
      | sessions: Map.delete(state.sessions, session),
        watchers: Map.delete(state.watchers, session),
        thread_subs: Map.delete(state.thread_subs, session)
    }
  end

  # --- Ветки (Р360) ---

  defp subscribe_threads(state, session, user_id, active, list_ids) do
    before = Map.get(state.thread_subs, session, %{active: false, member_lists: []})

    lists =
      list_ids
      |> Enum.uniq()
      |> Enum.filter(&thread_visible?(state, user_id, &1))
      |> Enum.take(@max_thread_lists)

    if active and not before.active do
      threads = Kitsulan.Threads.with_counts(Map.values(state.threads))
      views = Kitsulan.Threads.visible(state, threads, user_id)
      send(session, {:thread_ephemeral, state.guild.id, {:thread_list_sync, views}})
    end

    for thread_id <- lists,
        thread_id not in before.member_lists,
        do: send_thread_list(state, session, thread_id)

    if active or lists != [] do
      put_in(state.thread_subs[session], %{active: active, member_lists: lists})
    else
      %{state | thread_subs: Map.delete(state.thread_subs, session)}
    end
  end

  defp thread_visible?(state, user_id, thread_id) do
    Map.has_key?(state.threads, thread_id) and Snapshot.visible?(state, user_id, thread_id)
  end

  defp members_changed?(old, new, thread_id) do
    case Map.fetch(old.threads, thread_id) do
      {:ok, thread} -> thread.members !== new.threads[thread_id].members
      :error -> true
    end
  end

  # Список участников ветки целиком — с участием в сообществе.
  defp send_thread_list(state, session, thread_id) do
    members = Kitsulan.Threads.entries(state, Map.values(state.threads[thread_id].members))

    send(session, {:thread_ephemeral, state.guild.id, {:thread_member_list, thread_id, members}})
  end

  # После команды: ушедшие из сообщества — не участники веток; подписанным на список участников ветки —
  # свежий список, если он изменился; невидимые больше ветки — из подписок.
  defp sync_threads(old, new) do
    new = Kitsulan.Threads.Commands.prune(old, new)

    if old.threads === new.threads and old.members === new.members do
      new
    else
      subs =
        Map.new(new.thread_subs, fn {session, sub} ->
          user_id = Map.get(new.sessions, session)

          lists =
            if user_id,
              do: Enum.filter(sub.member_lists, &thread_visible?(new, user_id, &1)),
              else: []

          for thread_id <- lists,
              members_changed?(old, new, thread_id),
              do: send_thread_list(new, session, thread_id)

          {session, %{sub | member_lists: lists}}
        end)

      %{new | thread_subs: subs}
    end
  end

  # --- Списки участников (Р76) ---

  # Список — у канала, который участнику виден; у категории и ссылки списка нет.
  defp list_visible?(state, user_id, channel_id) do
    case Map.fetch(state.channels, channel_id) do
      {:ok, %{kind: kind}} when kind not in [:category, :link] ->
        Permissions.has?(Permissions.in_channel(state, user_id, channel_id), :view_channel)

      _ ->
        false
    end
  end

  defp route_member_list(state, session, channel_id, ranges, reset?, row_ops) do
    rules = Permissions.view_rules(state, state.channels[channel_id])
    list_id = MemberList.id(rules)

    state =
      case Map.fetch(state.member_lists, session) do
        {:ok, %{list_id: old}} when old != list_id ->
          leave_list(
            %{state | member_lists: Map.delete(state.member_lists, session)},
            session,
            old
          )

        _ ->
          state
      end

    {state, pid} = ensure_list(state, list_id, rules)
    MemberList.subscribe(pid, session, channel_id, ranges, reset?, row_ops)
    route = %{list_id: list_id, channel_id: channel_id, ranges: ranges, row_ops: row_ops}
    %{state | member_lists: Map.put(state.member_lists, session, route)}
  end

  defp drop_member_list(state, session) do
    case Map.pop(state.member_lists, session) do
      {nil, _} -> state
      {route, rest} -> leave_list(%{state | member_lists: rest}, session, route.list_id)
    end
  end

  defp ensure_list(state, list_id, rules) do
    case Map.fetch(state.lists, list_id) do
      {:ok, list} ->
        if list.idle, do: Process.cancel_timer(list.idle)
        {put_in(state.lists[list_id].idle, nil), list.pid}

      :error ->
        perms = %State{guild: state.guild, roles: state.roles, members: state.members}
        {:ok, pid} = MemberList.start(self(), state.guild.id, list_id, rules, perms)
        list = %{pid: pid, ref: Process.monitor(pid), idle: nil}
        {put_in(state.lists[list_id], list), pid}
    end
  end

  # Сессия ушла со списка; последний подписчик — список засыпает и ждёт.
  defp leave_list(state, session, list_id) do
    case Map.fetch(state.lists, list_id) do
      {:ok, list} ->
        MemberList.unsubscribe(list.pid, session)

        if routed?(state, list_id) or list.idle != nil do
          state
        else
          timer = Process.send_after(self(), {:member_list_idle, list_id}, list_idle_ms())
          put_in(state.lists[list_id].idle, timer)
        end

      :error ->
        state
    end
  end

  # Список без подписчиков живёт ещё столько: переход между каналами с одним
  # списком его не перезапускает.
  defp list_idle_ms, do: Application.get_env(:kitsulan, :member_list_idle_ms, 30_000)

  defp routed?(state, list_id),
    do: Enum.any?(state.member_lists, fn {_session, route} -> route.list_id == list_id end)

  defp list_down(state, list_id, reason) do
    state = %{state | lists: Map.delete(state.lists, list_id)}

    if reason != :normal and routed?(state, list_id),
      do: Process.send_after(self(), {:member_list_restart, list_id}, @list_restart_ms)

    state
  end

  # После команды: спискам — изменившиеся гильдия, роли, участники; сессиям —
  # другой список, если у канала сменились правила видимости, или отписка,
  # если канал больше не виден.
  defp sync_member_lists(old, new, events) do
    # Не менялись — тот же терм: сравнение мгновенное.
    parts =
      [
        guild: {old.guild, new.guild},
        roles: {old.roles, new.roles},
        members: {old.members, new.members}
      ]
      |> Enum.reject(fn {_key, {before, now}} -> before === now end)
      |> Map.new(fn {key, {_before, now}} -> {key, now} end)

    if parts == %{} and old.channels === new.channels do
      new
    else
      if parts != %{} do
        users = for {:member_added, _member, user} <- events, do: user

        for {_id, list} <- new.lists,
            do: MemberList.parts(list.pid, Map.put(parts, :users, users))
      end

      Enum.reduce(new.member_lists, new, fn {session, route}, state ->
        user_id = Map.get(state.sessions, session)

        cond do
          user_id == nil or not list_visible?(state, user_id, route.channel_id) ->
            drop_member_list(state, session)

          MemberList.id(Permissions.view_rules(state, state.channels[route.channel_id])) !=
              route.list_id ->
            route_member_list(state, session, route.channel_id, route.ranges, true, route.row_ops)

          true ->
            state
        end
      end)
    end
  end

  # Участники в сети — по Kitsulan.Presence.
  defp online(state) do
    for {user_id, _} <- state.members,
        Presence.status(user_id) != :offline,
        into: MapSet.new(),
        do: user_id
  end

  defp schedule_counts(%State{counts_timer: nil} = state) do
    interval = Application.get_env(:kitsulan, :guild_counts_interval_ms, 5_000)
    %{state | counts_timer: Process.send_after(self(), :flush_counts, interval)}
  end

  defp schedule_counts(state), do: state

  # Команда с записью в журнал действий (Р363) — в одной транзакции с ней (Р149): до команды проекция снимает
  # то, чего после неё не прочесть, после — пишет записи. Отказ откатывает всё.
  defp apply_command(command, state) do
    if AuditTrail.journaled?(command) do
      Repo.transaction(fn ->
        captured = AuditTrail.capture(command, state)

        case Kitsulan.Command.apply(command, state) do
          {:ok, reply, %State{} = new_state, events} = result ->
            AuditTrail.record!(command, captured, reply, state, new_state, events)
            result

          {:error, %Error{}} = error ->
            Repo.rollback(error)

          other ->
            other
        end
      end)
      |> case do
        {:ok, result} -> result
        {:error, {:error, %Error{}} = error} -> error
      end
    else
      Kitsulan.Command.apply(command, state)
    end
  end

  # Команда изнутри процесса сообщества (не по вызову снаружи) — с рассылкой событий, как `{:run, …}`.
  defp run_inside(state, command) do
    case Kitsulan.Command.apply(command, state) do
      {:ok, _reply, %State{} = new_state, events} -> dispatch(state, new_state, events)
      {:error, %Error{}} -> state
    end
  end

  # События — тем подписанным сессиям, кому они видны (Fanout); вступившим —
  # через их PubSub `user:<id>`, ведь их сессии ещё не подписаны.
  defp dispatch(old, new, events) do
    {removed, events} = Enum.split_with(events, &match?({:visit_removed, _, _}, &1))
    if Enum.any?(events, &match?({:member_removed, _}, &1)), do: Kitsulan.Files.Releaser.kick()
    for {pid, message} <- Fanout.deliveries(old, new, events), do: send(pid, message)

    # При переходе через порог меняется аудитория даже у тех, кто остался.
    if map_size(old.members) <= 200 != map_size(new.members) <= 200 do
      for {pid, _} <- new.sessions, do: send(pid, {:profile_invalidated, 0})
    end

    for user_id <- Fanout.joined(events) do
      Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user_id}", {:joined_guild, new.guild.id})
    end

    Kitsulan.Guilds.Visit.publish(old, new, events ++ removed)
    Kitsulan.BotEvents.publish(new, events)

    # Версия потока аккаунта — следом за событиями изменения: от одного
    # отправителя к сессии порядок сохраняется (Р87).
    for {:account_version, user_id, version} <- events, do: Account.announce(user_id, version)

    # Сессии бывших участников гильдии больше не слушают.
    sessions =
      Map.filter(new.sessions, fn {_pid, user_id} -> Map.has_key?(new.members, user_id) end)

    watchers = Map.take(new.watchers, Map.keys(sessions))

    # Отправил сообщение — «печатает…» погасло у клиентов само; следующий
    # StartTyping того же автора не глушить.
    sent = for {:message_created, m, _pts, _people} <- events, do: {m.author_id, m.channel_id}

    # Состав изменился — пересчитать «в сети» и разослать счётчики.
    new =
      if map_size(new.members) != map_size(old.members),
        do: schedule_counts(%{new | online: online(new)}),
        else: new

    new = %{new | sessions: sessions, watchers: watchers, typing: Map.drop(new.typing, sent)}
    new = sync_member_lists(old, new, events)
    new = sync_threads(old, new)

    # Права голосовых подключений — после любой команды (Р256, Р259).
    Voice.after_change(old, new)
  end
end
