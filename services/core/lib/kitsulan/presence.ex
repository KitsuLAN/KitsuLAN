defmodule Kitsulan.Presence do
  @moduledoc """
  Присутствие пользователей (Р21). Статус — у пользователя, не у гильдии и
  не у устройства: действует последний явно выставленный статус среди его
  подключённых сессий; подключённых нет — `:offline`. «С телефона» (29.11) —
  все подключённые сессии с телефона: значок телефона, как в Discord.
  Статус-текст (Р293) — из настроек аккаунта: его говорят сессии с версией
  настроек, действует новейший. У «не в сети» и невидимки его нет.

  Читается из ETS без блокировок (`status/1`); пишет только этот процесс.
  Он следит за сессиями (`monitor`): сессия завершилась — её статус снят.
  Изменение итогового статуса уходит процессам гильдий пользователя
  (тем, что запущены: у незапущенной гильдии нет подписанных сессий), а
  они рассылают его тем, кому он виден.
  """

  use GenServer

  alias Kitsulan.Guilds
  alias Kitsulan.Settings.CustomStatus

  @table __MODULE__

  @type status :: :online | :idle | :do_not_disturb | :offline

  @typedoc """
  Присутствие, как его видят другие: статус, с телефона ли, статус-текст. Погасший по сроку
  статус-текст здесь остаётся — его не отдаёт ядро на выходе (`CustomStatus.live/1`).
  """
  @type t :: {status(), boolean(), CustomStatus.t() | nil}

  @typedoc "Статус-текст из настроек и версия настроек (`Kitsulan.Settings.custom_status/1`)."
  @type custom :: {CustomStatus.t() | nil, non_neg_integer()}

  @offline {:offline, false, nil}

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Присутствие пользователя; нет ни одной подключённой сессии — «не в сети»."
  @spec current(non_neg_integer()) :: t()
  def current(user_id) do
    case :ets.lookup(@table, user_id) do
      [{^user_id, status, mobile, custom}] -> {status, mobile, custom}
      [] -> @offline
    end
  end

  @doc "Статус пользователя; нет ни одной подключённой сессии — `:offline`."
  @spec status(non_neg_integer()) :: status()
  def status(user_id), do: elem(current(user_id), 0)

  @doc "Все подключённые сессии пользователя — с телефона; не в сети — `false`."
  @spec mobile?(non_neg_integer()) :: boolean()
  def mobile?(user_id), do: elem(current(user_id), 1)

  @doc """
  Статус сессии, с телефона ли она и статус-текст, который она знает из
  настроек. `:offline` от подключённой сессии — «невидимка»; сессия без
  соединения снимает свой статус через `disconnect/2`.
  """
  @spec set(non_neg_integer(), pid(), status(), boolean(), custom()) :: :ok
  def set(user_id, session, status, mobile \\ false, custom \\ {nil, 0}),
    do: GenServer.call(__MODULE__, {:set, user_id, session, status, mobile, custom})

  @doc """
  Настройки изменились — статус-текст из них. Статус сессии не трогает; не в
  сети — не нужен: сессия скажет его в `set/5`.
  """
  @spec put_custom_status(non_neg_integer(), custom()) :: :ok
  def put_custom_status(user_id, custom),
    do: GenServer.call(__MODULE__, {:custom_status, user_id, custom})

  @doc "Соединение сессии оборвалось — её статус больше не в счёт (до `set/3` после Resume)."
  @spec disconnect(non_neg_integer(), pid()) :: :ok
  def disconnect(user_id, session),
    do: GenServer.call(__MODULE__, {:disconnect, user_id, session})

  # --- GenServer ---

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :protected, :set, read_concurrency: true])

    # sessions: user_id => %{session_pid => {status, установлен_когда, с_телефона}};
    # customs: user_id => `t:custom/0` — у тех, кто в sessions;
    # monitors: ref => {user_id, pid}; watched: pid => ref — чтобы не следить дважды.
    {:ok, %{sessions: %{}, customs: %{}, monitors: %{}, watched: %{}}}
  end

  @impl true
  def handle_call({:set, user_id, session, status, mobile, custom}, _from, state) do
    state = state |> ensure_monitor(user_id, session) |> put_custom(user_id, custom)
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

  def handle_call({:custom_status, user_id, custom}, _from, state) do
    if Map.has_key?(state.sessions, user_id),
      do: {:reply, :ok, state |> put_custom(user_id, custom) |> recompute(user_id)},
      else: {:reply, :ok, state}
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

  # Новейший по версии настроек: сессия могла прочесть их до чужой правки.
  defp put_custom(state, user_id, {_status, version} = custom) do
    customs =
      Map.update(state.customs, user_id, custom, fn {_, known} = old ->
        if version > known, do: custom, else: old
      end)

    %{state | customs: customs}
  end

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
    case Map.get(state.sessions, user_id) do
      nil ->
        state

      own ->
        case Map.delete(own, session) do
          empty when empty == %{} ->
            %{
              state
              | sessions: Map.delete(state.sessions, user_id),
                customs: Map.delete(state.customs, user_id)
            }

          own ->
            %{state | sessions: Map.put(state.sessions, user_id, own)}
        end
    end
  end

  # Итог — последний выставленный статус среди подключённых сессий; с телефона —
  # если все они с телефона. Изменилось что угодно — рассылка, как смена статуса.
  defp recompute(state, user_id) do
    presence =
      case Map.get(state.sessions, user_id) do
        nil ->
          @offline

        own ->
          sessions = Map.values(own)
          {status, _stamp, _mobile} = Enum.max_by(sessions, fn {_status, stamp, _} -> stamp end)
          mobile = Enum.all?(sessions, fn {_status, _stamp, mobile} -> mobile end)
          {custom, _version} = Map.get(state.customs, user_id, {nil, 0})
          if status == :offline, do: @offline, else: {status, mobile, custom}
      end

    if presence != current(user_id) do
      case presence do
        @offline -> :ets.delete(@table, user_id)
        {status, mobile, custom} -> :ets.insert(@table, {user_id, status, mobile, custom})
      end

      announce(user_id, presence)
    end

    state
  end

  defp announce(user_id, presence) do
    for guild_id <- Guilds.member_guild_ids(user_id),
        do: Guilds.Server.presence(guild_id, user_id, presence)

    :ok
  end
end
