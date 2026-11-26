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
  alias Kitsulan.Guilds.{Fanout, Snapshot, State}

  @registry Kitsulan.Guilds.Registry
  @supervisor Kitsulan.Guilds.Supervisor
  @idle_ms 30 * 60_000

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

  @impl true
  def init(guild_id) do
    case State.load(guild_id) do
      {:ok, state} -> {:ok, state, @idle_ms}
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

  @impl true
  def handle_info({:DOWN, _ref, :process, session, _reason}, state) do
    {:noreply, %{state | sessions: Map.delete(state.sessions, session)}, @idle_ms}
  end

  # Простой: без подписанных сессий процесс не нужен.
  def handle_info(:timeout, %State{sessions: sessions} = state) when map_size(sessions) == 0,
    do: {:stop, :normal, state}

  def handle_info(:timeout, state), do: {:noreply, state, @idle_ms}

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

    %{new | sessions: sessions}
  end
end
