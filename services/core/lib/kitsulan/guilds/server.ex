defmodule Kitsulan.Guilds.Server do
  @moduledoc """
  Процесс гильдии — единственный писатель её данных (docs/REWORK_PLAN.md
  § 5.1). Держит `Kitsulan.Guilds.State` и применяет команды по одной, так
  что гонок по позициям, использованиям инвайтов и правам нет.

  Команда — функция над состоянием:

      fn state -> {:ok, ответ, новое_состояние, события}
                | {:stop, ответ, события}      # гильдия удалена
                | {:error, %Kitsulan.Error{}}
      end

  После успешной записи события адресно уходят подписанным сессиям шлюза —
  тем, кому они видны (`Kitsulan.Guilds.Fanout`).

  Процесс запускается при первом обращении и останавливается после
  30 минут без вызовов, если на гильдию не подписана ни одна сессия.
  Если команда упала, процесс отвечает INTERNAL и
  перечитывает состояние из базы: запись в базу атомарна, а память могла
  отстать от неё.
  """

  use GenServer, restart: :transient

  require Logger

  alias Kitsulan.Error
  alias Kitsulan.Guilds.{Fanout, Permissions, Snapshot, State}
  alias Kitsulan.Presence

  @registry Kitsulan.Guilds.Registry
  @supervisor Kitsulan.Guilds.Supervisor
  @idle_ms 30 * 60_000
  @typing_ttl_ms 8_000
  @max_watched 200

  def start_link(guild_id), do: GenServer.start_link(__MODULE__, guild_id, name: via(guild_id))

  @doc "Применяет команду к гильдии. Гильдии нет — NOT_FOUND."
  @spec run(non_neg_integer(), (State.t() -> term())) :: {:ok, term()} | {:error, Error.t()}
  def run(guild_id, command) do
    case ensure_started(guild_id) do
      {:ok, pid} -> call(pid, guild_id, command)
      :not_found -> {:error, Error.new(:not_found, "гильдия не найдена")}
    end
  end

  defp call(pid, guild_id, command) do
    GenServer.call(pid, {:run, command})
  catch
    # Процесс как раз остановился по простою — запустим заново.
    :exit, {reason, _} when reason in [:noproc, :normal] -> run(guild_id, command)
  end

  defp ensure_started(guild_id) do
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

  defp via(guild_id), do: {:via, Registry, {@registry, guild_id}}

  @doc "Статус участника изменился (Kitsulan.Presence). Гильдия не запущена — некому слать."
  def presence(guild_id, user_id, status),
    do: cast_running(guild_id, {:presence, user_id, status})

  @doc "Профиль участника изменился (`Kitsulan.Profiles`): всем подписанным сессиям."
  def user_updated(guild_id, user), do: cast_running(guild_id, {:user_updated, user})

  @doc "«Печатает…» в канале — от сессии участника."
  def typing(guild_id, user_id, channel_id),
    do: cast_running(guild_id, {:typing, user_id, channel_id})

  @doc "За чьим присутствием следит сессия (WatchPresence); пустой список — перестать."
  def watch(guild_id, session, user_ids), do: cast_running(guild_id, {:watch, session, user_ids})

  defp cast_running(guild_id, message) do
    case Registry.lookup(@registry, guild_id) do
      [{pid, _}] -> GenServer.cast(pid, message)
      [] -> :ok
    end
  end

  @impl true
  def init(guild_id) do
    case State.load(guild_id) do
      {:ok, state} -> {:ok, %{state | online: online(state)}, @idle_ms}
      :not_found -> :ignore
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

  def handle_call({:run, command}, _from, %State{} = state) do
    case command.(state) do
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
          {:reply, {:error, Error.new(:internal, "команда гильдии упала")},
           %{fresh | sessions: state.sessions}, @idle_ms}

        :not_found ->
          {:stop, :normal, {:error, Error.new(:not_found, "гильдия не найдена")}, state}
      end
  end

  # --- Присутствие, «печатает…», наблюдение (мимолётное, Р21) ---

  @impl true
  def handle_cast({:presence, user_id, status}, %State{} = state) do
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

      {:noreply, schedule_counts(%{state | online: online}), @idle_ms}
    else
      {:noreply, state, @idle_ms}
    end
  end

  def handle_cast({:user_updated, user}, %State{} = state) do
    if Map.has_key?(state.members, user.id) do
      for {pid, _viewer} <- state.sessions, do: send(pid, {:user_updated, user})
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
            do: send(pid, {:typing, state.guild.id, channel_id, user_id, @typing_ttl_ms})

        typing =
          state.typing
          |> Map.reject(fn {_k, at} -> now - at > @typing_ttl_ms end)
          |> Map.put(key, now)

        {:noreply, %{state | typing: typing}, @idle_ms}
    end
  end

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

  @impl true
  def handle_info({:DOWN, _ref, :process, session, _reason}, state) do
    state = %{
      state
      | sessions: Map.delete(state.sessions, session),
        watchers: Map.delete(state.watchers, session)
    }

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

  # Простой: без подписанных сессий процесс не нужен.
  def handle_info(:timeout, %State{sessions: sessions} = state) when map_size(sessions) == 0,
    do: {:stop, :normal, state}

  def handle_info(:timeout, state), do: {:noreply, state, @idle_ms}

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

  # События — тем подписанным сессиям, кому они видны (Fanout); вступившим —
  # через их PubSub `user:<id>`, ведь их сессии ещё не подписаны.
  defp dispatch(old, new, events) do
    for {pid, message} <- Fanout.deliveries(old, new, events), do: send(pid, message)

    for user_id <- Fanout.joined(events) do
      Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user_id}", {:joined_guild, new.guild.id})
    end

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

    %{new | sessions: sessions, watchers: watchers, typing: Map.drop(new.typing, sent)}
  end
end
