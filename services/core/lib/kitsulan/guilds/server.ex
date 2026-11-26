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

  События после успешной записи уходят в PubSub `guild:<id>` как
  `{:guild_event, guild_id, событие}`; их разошлёт шлюз (Ш4).

  Процесс запускается при первом обращении и останавливается после
  30 минут без вызовов. Если команда упала, процесс отвечает INTERNAL и
  перечитывает состояние из базы: запись в базу атомарна, а память могла
  отстать от неё.
  """

  use GenServer, restart: :transient

  require Logger

  alias Kitsulan.Error
  alias Kitsulan.Guilds.State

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

  @impl true
  def handle_call({:run, command}, _from, %State{} = state) do
    case command.(state) do
      {:ok, reply, %State{} = new_state, events} ->
        publish(new_state.guild.id, events)
        {:reply, {:ok, reply}, new_state, @idle_ms}

      {:stop, reply, events} ->
        publish(state.guild.id, events)
        {:stop, :normal, {:ok, reply}, state}

      {:error, %Error{}} = error ->
        {:reply, error, state, @idle_ms}
    end
  rescue
    exception ->
      Logger.error(Exception.format(:error, exception, __STACKTRACE__))

      case State.load(state.guild.id) do
        {:ok, fresh} ->
          {:reply, {:error, Error.new(:internal, "команда гильдии упала")}, fresh, @idle_ms}

        :not_found ->
          {:stop, :normal, {:error, Error.new(:not_found, "гильдия не найдена")}, state}
      end
  end

  @impl true
  def handle_info(:timeout, state), do: {:stop, :normal, state}

  defp publish(guild_id, events) do
    for event <- events do
      Phoenix.PubSub.broadcast(
        Kitsulan.PubSub,
        "guild:#{guild_id}",
        {:guild_event, guild_id, event}
      )
    end

    :ok
  end
end
