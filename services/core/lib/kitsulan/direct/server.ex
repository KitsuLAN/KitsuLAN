defmodule Kitsulan.Direct.Server do
  @moduledoc """
  Процесс личного канала — единственный писатель его данных, как процесс
  гильдии (Р37): выдаёт `pts`, пишет сообщения и участников. Команда —
  функция над `Kitsulan.Direct.State` (`Kitsulan.Direct.Commands`). Здесь же
  живёт звонок (Р283): голос канала (`Kitsulan.Direct.Voice`) и вызов
  (`Kitsulan.Direct.Call`).

  События уходят участникам через их PubSub `user:<id>`: подписываться
  на канал сессиям не нужно. Запускается при первом обращении и
  останавливается после 30 минут без вызовов — если не идёт звонок: шлюз у
  людей мог оборваться, а звонок идёт.
  """

  use GenServer, restart: :transient

  require Logger

  alias Kitsulan.{Direct, Error}
  alias Kitsulan.Direct.{Call, GroupChat, State, Voice}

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
  @spec run(non_neg_integer(), Kitsulan.Command.t()) :: {:ok, term()} | {:error, Error.t()}
  def run(channel_id, command) do
    case ensure_started(channel_id) do
      {:ok, pid} -> call(pid, channel_id, command)
      :not_found -> {:error, Error.new(:not_found, "канал не найден")}
    end
  end

  # --- Звонок (Р283) ---

  @doc """
  Кадр `UpdateVoiceState` с `guild_id` 0 от сессии участника. Ответ — `{:server, сведения}`,
  `:updated` или отказ (`Kitsulan.Voice.Connections.update/5`); канала нет — отказ.
  """
  def voice_update(channel_id, session, user_id, frame) do
    case ensure_started(channel_id) do
      {:ok, pid} -> GenServer.call(pid, {:voice_update, session, user_id, frame})
      :not_found -> {:error, :permission_denied}
    end
  catch
    :exit, {reason, _} when reason in [:noproc, :normal] ->
      voice_update(channel_id, session, user_id, frame)
  end

  @doc """
  Событие голоса от LiveKit, сверки или другого места (`Kitsulan.Voice`). Канала нет —
  `:not_found`: участников его комнаты LiveKit уберут.
  """
  @spec voice_event(non_neg_integer(), term()) :: :ok | :not_found
  def voice_event(channel_id, event) do
    case ensure_started(channel_id) do
      {:ok, pid} -> GenServer.cast(pid, {:voice_event, event})
      :not_found -> :not_found
    end
  end

  @doc "Пересчитать звонок: кто-то кого-то заблокировал. Процесс не запущен — звонка нет."
  def recheck(channel_id) do
    case running(channel_id) do
      {:ok, pid} -> GenServer.cast(pid, :recheck)
      :none -> :ok
    end
  end

  def group_changed(id, blocked \\ nil) do
    case running(id) do
      {:ok, pid} -> GenServer.call(pid, {:group_changed, blocked})
      :none -> :ok
    end
  catch
    :exit, {reason, _} when reason in [:noproc, :normal] -> :ok
  end

  @doc "Идущий звонок канала (`DirectCall`) или `nil`; процесс не запущен — звонка нет."
  @spec call_view(non_neg_integer()) :: map() | nil
  def call_view(channel_id) do
    case running(channel_id) do
      {:ok, pid} -> GenServer.call(pid, :call_view)
      :none -> nil
    end
  catch
    :exit, _ -> nil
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

  # Процесс личного канала — на узле-владельце (Р342, как у сообществ): найти или запустить там.
  defp ensure_started(channel_id),
    do:
      Kitsulan.Cluster.Places.at_owner({:direct, channel_id}, __MODULE__, :ensure_local, [
        channel_id
      ])

  defp running(channel_id),
    do:
      Kitsulan.Cluster.Places.at_owner({:direct, channel_id}, __MODULE__, :running_local, [
        channel_id
      ])

  @doc false
  def running_local(channel_id) do
    case Registry.lookup(@registry, channel_id) do
      [{pid, _}] -> {:ok, pid}
      [] -> :none
    end
  end

  @doc false
  def ensure_local(channel_id) do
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
  def handle_call({:group_changed, blocked}, _from, %State{group: true} = state) do
    {:reply, :ok, reconcile(state, blocked), @idle_ms}
  end

  def handle_call({:voice_update, session, user_id, frame}, _from, %State{group: true} = state) do
    {:ok, {reply, updated, events}} =
      Kitsulan.Repo.transaction(fn ->
        Kitsulan.Repo.query!("SELECT id FROM direct_groups WHERE id=$1 FOR UPDATE", [
          state.channel_id
        ])

        state = reconcile(state)

        if Map.has_key?(state.participants, user_id) do
          {reply, next} = Voice.update(state, session, user_id, frame)
          {next, events} = Call.record_group(next, user_id)
          {reply, next, events}
        else
          {{:error, :permission_denied}, state, []}
        end
      end)

    dispatch(updated, events)
    {:reply, reply, refresh(updated), @idle_ms}
  end

  def handle_call({:voice_update, session, user_id, frame}, _from, %State{} = state) do
    {reply, state} = Voice.update(state, session, user_id, frame)
    {:reply, reply, refresh(state), @idle_ms}
  end

  def handle_call(:call_view, _from, %State{} = state),
    do: {:reply, Call.view(state), state, @idle_ms}

  def handle_call({:run, command}, _from, %State{} = state) do
    result =
      if state.group,
        do: Kitsulan.Direct.GroupChat.run(state, command),
        else: Kitsulan.Command.apply(command, state)

    case result do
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

      # Состояние времени работы — не из базы, его сохранить: звонок идёт.
      fresh = %{
        fresh
        | typing: state.typing,
          voice_joins: state.voice_joins,
          voice: state.voice,
          call: state.call
      }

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

  def handle_cast({:voice_event, event}, %State{group: true} = state),
    do: {:noreply, state |> reconcile() |> Voice.event(event) |> refresh(), @idle_ms}

  def handle_cast({:voice_event, event}, %State{} = state),
    do: {:noreply, state |> Voice.event(event) |> refresh(), @idle_ms}

  def handle_cast(:recheck, %State{} = state),
    do: {:noreply, state |> Voice.recheck() |> refresh(), @idle_ms}

  @impl true
  # Узел больше не владелец канала (Р342): уйти после текущей команды.
  def handle_info(:handoff, state), do: {:stop, :normal, state}

  # Состав сменился, а канал остался здесь (Р343): подключения звонка — владельцам учёта.
  def handle_info(:reclaim, state), do: {:noreply, Voice.reclaim(state)}

  def handle_info({:voice_expire, connection_id}, state),
    do: {:noreply, state |> Voice.event({:expire, connection_id}) |> refresh(), @idle_ms}

  def handle_info({:ring_timeout, user_id, token}, state) do
    {state, events} = Call.ring_timeout(state, user_id, token)
    dispatch(state, events)
    {:noreply, state, @idle_ms}
  end

  def handle_info(:timeout, state) do
    if Call.active?(state),
      do: {:noreply, state, @idle_ms},
      else: {:stop, :normal, state}
  end

  defp reconcile(state, blocked \\ nil) do
    members = GroupChat.roster(state.channel_id)
    changed = for {id, old} <- state.voice_joins, old != members[id], do: id

    changed =
      case blocked do
        {actor, target} ->
          if Kitsulan.Voice.Connections.of_user(state, actor) != [],
            do: [target | changed],
            else: changed

        nil ->
          changed
      end

    state = %{state | participants: members, voice_joins: members}

    state =
      Enum.reduce(changed, state, fn user, acc ->
        Enum.reduce(Kitsulan.Voice.Connections.of_user(acc, user), acc, fn conn, remaining ->
          Kitsulan.Voice.Connections.disconnect(remaining, Voice, conn.connection_id)
        end)
      end)

    state |> Call.forget(changed) |> refresh()
  end

  # Звонок после изменения голоса: разослать новое.
  defp refresh(state) do
    {state, events} = Call.refresh(state)
    dispatch(state, events)
    state
  end

  # События — тем участникам, кто видит канал; адресные — своему адресату.
  defp dispatch(state, events) do
    visible = for {user_id, %{visible: true}} <- state.participants, do: user_id
    unless state.group, do: Kitsulan.BotEvents.direct(visible, events)

    for event <- events do
      case event do
        {:direct_channel_closed, user_id, channel_id} ->
          send_to(user_id, {:direct_channel_closed, channel_id})

        {:direct_pins_updated, user_id, version, ids} ->
          send_to(user_id, {:direct_pins_updated, version, ids})

        {:direct_channel_created, user_id, view} ->
          send_to(user_id, {:direct_channel_created, view})

          # Пока диалог был скрыт, события звонка этому участнику не доставлялись.
          # При обычном вызове обновление уже идёт следом за записью в истории.
          if call = Call.view(state) do
            unless List.keymember?(events, :direct_call, 0),
              do: send_to(user_id, {:direct_call, call})
          end

        {:read_states_changed, channel_id, marks} when state.group ->
          for {user_id, mark} <- marks,
              member = state.participants[user_id],
              member,
              do:
                send_to(
                  user_id,
                  {:group_event, channel_id, member.join_id,
                   {:read_state_changed, 0, channel_id, mark}}
                )

        {:read_states_changed, channel_id, marks} ->
          for {user_id, mark} <- marks,
              do: send_to(user_id, {:read_state_changed, 0, channel_id, mark})

        {:notification_settings_updated, user_id, setting} ->
          send_to(user_id, {:notification_settings_updated, setting})

        # Версия потока аккаунта — следом за событием изменения (Р87).
        {:account_version, user_id, version} ->
          Kitsulan.Account.announce(user_id, version)

        # Звонок (Р283) — мимолётное, тем, кому канал виден.
        {:direct_call, _} = event when state.group ->
          group_call_event(state, event)

        {:direct_call_ended, _} = event when state.group ->
          group_call_event(state, event)

        {:direct_call, view} ->
          for user_id <- visible, do: send_to(user_id, {:direct_call, view})

        {:direct_call_ended, channel_id} ->
          for user_id <- visible, do: send_to(user_id, {:direct_call_ended, channel_id})

        message_event when state.group ->
          for {user_id, member} <- state.participants,
              event = Kitsulan.Direct.GroupChat.visible(message_event, member),
              event,
              do:
                send_to(
                  user_id,
                  {:group_event, state.channel_id, member.join_id,
                   {:direct_event, state.channel_id, event}}
                )

        message_event ->
          for user_id <- visible,
              do: send_to(user_id, {:direct_event, state.channel_id, message_event})
      end
    end
  end

  defp group_call_event(state, event) do
    for {id, member} <- state.participants do
      visible =
        case event do
          {:direct_call, view} when view.message_id < member.history_floor ->
            {:direct_call, %{view | message_id: 0}}

          _ ->
            event
        end

      send_to(id, {:group_event, state.channel_id, member.join_id, visible})
    end
  end

  defp send_to(user_id, message),
    do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user_id}", message)
end
