defmodule Kitsulan.Presence do
  @moduledoc """
  Присутствие пользователей (Р21). Статус — у пользователя, не у гильдии и
  не у устройства: действует последний явно выставленный статус среди его
  подключённых сессий; подключённых нет — `:offline`.

  Читается из ETS без блокировок (`status/1`); пишет только этот процесс.
  Он следит за сессиями (`monitor`): сессия завершилась — её статус снят.
  Изменение итогового статуса уходит процессам гильдий пользователя
  (тем, что запущены: у незапущенной гильдии нет подписанных сессий), а
  они рассылают его тем, кому он виден.
  """

  use GenServer

  alias Kitsulan.Guilds

  @table __MODULE__

  @type status :: :online | :idle | :do_not_disturb | :offline

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Статус пользователя; нет ни одной подключённой сессии — `:offline`."
  @spec status(non_neg_integer()) :: status()
  def status(user_id) do
    case :ets.lookup(@table, user_id) do
      [{^user_id, status}] -> status
      [] -> :offline
    end
  end

  @doc """
  Статус сессии. `:offline` от подключённой сессии — «невидимка»; сессия
  без соединения снимает свой статус через `disconnect/2`.
  """
  @spec set(non_neg_integer(), pid(), status()) :: :ok
  def set(user_id, session, status),
    do: GenServer.call(__MODULE__, {:set, user_id, session, status})

  @doc "Соединение сессии оборвалось — её статус больше не в счёт (до `set/3` после Resume)."
  @spec disconnect(non_neg_integer(), pid()) :: :ok
  def disconnect(user_id, session),
    do: GenServer.call(__MODULE__, {:disconnect, user_id, session})

  # --- GenServer ---

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :protected, :set, read_concurrency: true])
    # sessions: user_id => %{session_pid => {status, установлен_когда}};
    # monitors: ref => {user_id, pid}; watched: pid => ref — чтобы не следить дважды.
    {:ok, %{sessions: %{}, monitors: %{}, watched: %{}}}
  end

  @impl true
  def handle_call({:set, user_id, session, status}, _from, state) do
    state = ensure_monitor(state, user_id, session)
    stamp = System.monotonic_time()

    state =
      update_in(
        state.sessions,
        &Map.update(&1, user_id, %{session => {status, stamp}}, fn s ->
          Map.put(s, session, {status, stamp})
        end)
      )

    {:reply, :ok, recompute(state, user_id)}
  end

  def handle_call({:disconnect, user_id, session}, _from, state) do
    {:reply, :ok, state |> drop_session(user_id, session) |> recompute(user_id)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, session, _reason}, state) do
    case Map.pop(state.monitors, ref) do
      {{user_id, ^session}, monitors} ->
        state = %{state | monitors: monitors, watched: Map.delete(state.watched, session)}
        {:noreply, state |> drop_session(user_id, session) |> recompute(user_id)}

      {nil, _} ->
        {:noreply, state}
    end
  end

  # --- Внутреннее ---

  defp ensure_monitor(state, user_id, session) do
    if Map.has_key?(state.watched, session) do
      state
    else
      ref = Process.monitor(session)

      %{
        state
        | monitors: Map.put(state.monitors, ref, {user_id, session}),
          watched: Map.put(state.watched, session, ref)
      }
    end
  end

  defp drop_session(state, user_id, session) do
    sessions =
      case Map.get(state.sessions, user_id) do
        nil ->
          state.sessions

        own ->
          own
          |> Map.delete(session)
          |> then(
            &if(&1 == %{},
              do: Map.delete(state.sessions, user_id),
              else: Map.put(state.sessions, user_id, &1)
            )
          )
      end

    %{state | sessions: sessions}
  end

  # Итог — последний выставленный статус среди подключённых сессий.
  defp recompute(state, user_id) do
    effective =
      case Map.get(state.sessions, user_id) do
        nil -> :offline
        own -> own |> Map.values() |> Enum.max_by(fn {_status, stamp} -> stamp end) |> elem(0)
      end

    if effective != status(user_id) do
      if effective == :offline,
        do: :ets.delete(@table, user_id),
        else: :ets.insert(@table, {user_id, effective})

      announce(user_id, effective)
    end

    state
  end

  defp announce(user_id, status) do
    for guild_id <- Guilds.member_guild_ids(user_id),
        do: Guilds.Server.presence(guild_id, user_id, status)

    :ok
  end
end
