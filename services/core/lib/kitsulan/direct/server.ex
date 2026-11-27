defmodule Kitsulan.Direct.Server do
  @moduledoc """
  Процесс личного канала — единственный писатель его данных, как процесс
  гильдии (Р37): выдаёт `pts`, пишет сообщения и участников. Команда —
  функция над `Kitsulan.Direct.State` (`Kitsulan.Direct.Commands`).

  События уходят двум участникам через их PubSub `user:<id>`: подписываться
  на канал сессиям не нужно. Запускается при первом обращении и
  останавливается после 30 минут без вызовов.
  """

  use GenServer, restart: :transient

  require Logger

  alias Kitsulan.{Direct, Error}
  alias Kitsulan.Direct.State

  @registry Kitsulan.Direct.Registry
  @supervisor Kitsulan.Direct.Supervisor
  @idle_ms 30 * 60_000
  @typing_ttl_ms 8_000

  def start_link(channel_id),
    do:
      GenServer.start_link(__MODULE__, channel_id,
        name: {:via, Registry, {@registry, channel_id}}
      )

  @doc "Применяет команду к каналу. Канала нет — NOT_FOUND."
  @spec run(non_neg_integer(), (State.t() -> term())) :: {:ok, term()} | {:error, Error.t()}
  def run(channel_id, command) do
    case ensure_started(channel_id) do
      {:ok, pid} -> call(pid, channel_id, command)
      :not_found -> {:error, Error.new(:not_found, "канал не найден")}
    end
  end

  @doc "«Печатает…» в личном канале — от сессии участника."
  def typing(channel_id, user_id) do
    case ensure_started(channel_id) do
      {:ok, pid} -> GenServer.cast(pid, {:typing, user_id})
      :not_found -> :ok
    end
  end

  defp call(pid, channel_id, command) do
    GenServer.call(pid, {:run, command})
  catch
    :exit, {reason, _} when reason in [:noproc, :normal] -> run(channel_id, command)
  end

  defp ensure_started(channel_id) do
    case Registry.lookup(@registry, channel_id) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        case DynamicSupervisor.start_child(@supervisor, {__MODULE__, channel_id}) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          :ignore -> :not_found
        end
    end
  end

  @impl true
  def init(channel_id) do
    case State.load(channel_id) do
      {:ok, state} -> {:ok, state, @idle_ms}
      :not_found -> :ignore
    end
  end

  @impl true
  def handle_call({:run, command}, _from, %State{} = state) do
    case command.(state) do
      {:ok, reply, %State{} = new_state, events} ->
        dispatch(new_state, events)
        {:reply, {:ok, reply}, new_state, @idle_ms}

      {:error, %Error{}} = error ->
        {:reply, error, state, @idle_ms}
    end
  rescue
    exception ->
      Logger.error(Exception.format(:error, exception, __STACKTRACE__))
      {:ok, fresh} = State.load(state.channel_id)
      {:reply, {:error, Error.new(:internal, "команда личного канала упала")}, fresh, @idle_ms}
  end

  # Не чаще половины срока; через блокировку и собеседнику, который канала
  # ещё не видит, — не уходит.
  @impl true
  def handle_cast({:typing, user_id}, %State{} = state) do
    now = System.monotonic_time(:millisecond)

    with %{peer_id: peer_id} <- state.participants[user_id],
         %{visible: true} <- state.participants[peer_id],
         false <-
           match?(
             {:ok, at} when now - at < div(@typing_ttl_ms, 2),
             Map.fetch(state.typing, user_id)
           ),
         true <- Direct.deliverable?(user_id, peer_id) do
      send_to(peer_id, {:typing, 0, state.channel_id, user_id, @typing_ttl_ms})
      {:noreply, put_in(state.typing[user_id], now), @idle_ms}
    else
      _ -> {:noreply, state, @idle_ms}
    end
  end

  @impl true
  def handle_info(:timeout, state), do: {:stop, :normal, state}

  # События — тем участникам, кто видит канал; адресные — своему адресату.
  defp dispatch(state, events) do
    visible = for {user_id, %{visible: true}} <- state.participants, do: user_id

    for event <- events do
      case event do
        {:direct_channel_created, user_id, view} ->
          send_to(user_id, {:direct_channel_created, view})

        {:read_states_changed, channel_id, user_ids} ->
          for user_id <- user_ids, do: send_to(user_id, {:read_state_changed, 0, channel_id})

        {:notification_settings_updated, user_id, setting} ->
          send_to(user_id, {:notification_settings_updated, setting})

        # Версия потока аккаунта — следом за событием изменения (Р87).
        {:account_version, user_id, version} ->
          Kitsulan.Account.announce(user_id, version)

        message_event ->
          for user_id <- visible,
              do: send_to(user_id, {:direct_event, state.channel_id, message_event})
      end
    end
  end

  defp send_to(user_id, message),
    do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user_id}", message)
end
