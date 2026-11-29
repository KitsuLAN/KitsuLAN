defmodule Kitsulan.Presence do
  @moduledoc """
  Присутствие пользователей (Р21). Статус — у пользователя, не у гильдии и
  не у устройства: действует последний явно выставленный статус среди его
  подключённых сессий; подключённых нет — `:offline`. «С телефона» (29.11) —
  все подключённые сессии с телефона: значок телефона, как в Discord.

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
      [{^user_id, status, _mobile}] -> status
      [] -> :offline
    end
  end

  @doc "Все подключённые сессии пользователя — с телефона; не в сети — `false`."
  @spec mobile?(non_neg_integer()) :: boolean()
  def mobile?(user_id) do
    case :ets.lookup(@table, user_id) do
      [{^user_id, _status, mobile}] -> mobile
      [] -> false
    end
  end

  @doc """
  Статус сессии и с телефона ли она. `:offline` от подключённой сессии —
  «невидимка»; сессия без соединения снимает свой статус через `disconnect/2`.
  """
  @spec set(non_neg_integer(), pid(), status(), boolean()) :: :ok
  def set(user_id, session, status, mobile \\ false),
    do: GenServer.call(__MODULE__, {:set, user_id, session, status, mobile})

  @doc "Соединение сессии оборвалось — её статус больше не в счёт (до `set/3` после Resume)."
  @spec disconnect(non_neg_integer(), pid()) :: :ok
  def disconnect(user_id, session),
    do: GenServer.call(__MODULE__, {:disconnect, user_id, session})

  # --- GenServer ---

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :protected, :set, read_concurrency: true])

    # sessions: user_id => %{session_pid => {status, установлен_когда, с_телефона}};
    # monitors: ref => {user_id, pid}; watched: pid => ref — чтобы не следить дважды.
    {:ok, %{sessions: %{}, monitors: %{}, watched: %{}}}
  end

  @impl true
  def handle_call({:set, user_id, session, status, mobile}, _from, state) do
    state = ensure_monitor(state, user_id, session)
    stamp = System.monotonic_time()

    state =
      update_in(
        state.sessions,
        &Map.update(&1, user_id, %{session => {status, stamp, mobile}}, fn s ->
          Map.put(s, session, {status, stamp, mobile})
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

  # Итог — последний выставленный статус среди подключённых сессий; с телефона —
  # если все они с телефона. Изменился любой — рассылка, как смена статуса.
  defp recompute(state, user_id) do
    {effective, mobile} =
      case Map.get(state.sessions, user_id) do
        nil ->
          {:offline, false}

        own ->
          sessions = Map.values(own)
          {status, _stamp, _mobile} = Enum.max_by(sessions, fn {_status, stamp, _} -> stamp end)
          {status, Enum.all?(sessions, fn {_status, _stamp, mobile} -> mobile end)}
      end

    mobile = effective != :offline and mobile

    if {effective, mobile} != {status(user_id), mobile?(user_id)} do
      if effective == :offline,
        do: :ets.delete(@table, user_id),
        else: :ets.insert(@table, {user_id, effective, mobile})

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
