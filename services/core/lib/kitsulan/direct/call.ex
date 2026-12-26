defmodule Kitsulan.Direct.Call do
  @moduledoc """
  Звонок в личном канале (Р283) — в процессе канала, без базы, как голос (Р258). Звонок идёт,
  пока кто-то в голосе канала (`Kitsulan.Direct.Voice`) или кому-то звонят; кончается, когда
  из голоса ушёл последний и никому не звонят.

  В группе первый вход после резерва создаёт запись даже при тихом старте.
  Адресный вызов учитывает настройки каждого, уход звонящего отменяет его вызовы.

  **Вызов** (`ring/2`) звенит собеседнику 30 секунд на всех его устройствах — как у Fluxer, с
  таймером на каждого вызываемого. Звенеть перестаёт, когда он вошёл в голос, отказался или
  звонящий отменил вызов (`stop_ringing/3`), или вышло время. Отказ звонка не кончает: кто в
  голосе, тот остаётся. Занятому (он в голосе в другом месте) звенит так же — клиент не играет
  звук сам. Допуск проверяет `Direct.Privacy`, тихий режим применяет клиент получателя.

  **Что видят участники** — `DirectCall` (`view/1`): кому звонят и кто в голосе. После каждого
  изменения процесс канала вызывает `refresh/1` и рассылает события, которые тот вернул: новое —
  `{:direct_call, вид}`, конец — `{:direct_call_ended, канал}`.

  **Запись в истории парного звонка** (Р284) — сообщение-звонок: создаётся при первом вызове (вход в голос без
  вызова записи не делает — собеседнику не звонили), автор — звонящий; собеседнику оно
  непрочитанное, как обычное сообщение. По концу звонка в нём — кто побывал в голосе и когда
  звонок кончился: кого в списке нет, тот звонок пропустил. Побывавшим оно прочитано, если после
  него в канале ничего не писали.
  """

  alias Kitsulan.{Direct, Error, Repo}
  alias Kitsulan.Direct.{Commands, State, Voice}
  alias Kitsulan.Messages.{ChannelState, ReadStates, Store}
  alias Kitsulan.Voice.Connections

  @ring_ms 30_000

  @typedoc """
  * `ringing` — кому звонят: id → `{метка, таймер}`; метка отличает таймер этого вызова от
    прежнего;
  * `message_id` — сообщение-звонок в истории канала (Р284); 0 — его нет;
  * `joined` — кто побывал в голосе звонка;
  * `sent` — последний разосланный вид.
  """
  @type t :: %__MODULE__{
          callers: %{non_neg_integer() => non_neg_integer()},
          ringing: %{non_neg_integer() => {reference(), reference()}},
          message_id: non_neg_integer(),
          joined: MapSet.t(non_neg_integer()),
          voice_node: non_neg_integer(),
          region_changed_at: integer() | nil,
          sent: map() | nil
        }
  defstruct callers: %{},
            voice_node: 0,
            region_changed_at: nil,
            ringing: %{},
            message_id: 0,
            joined: MapSet.new(),
            sent: nil

  def check_group(%State{group: true} = state, actor),
    do: {:ok, Voice.admits?(state, actor, state.channel_id), state, []}

  def check_group(_, _), do: {:error, Error.new(:not_found, "канал не найден")}

  def ring(%State{group: false} = state, actor, _targets), do: ring(state, actor)

  def ring(%State{group: true} = state, actor, targets) do
    ids = Map.keys(state.participants) -- [actor]
    requested = if targets == [], do: ids, else: Enum.uniq(targets)

    cond do
      not Map.has_key?(state.participants, actor) ->
        {:error, Error.new(:not_found, "канал не найден")}

      not connected?(state, actor) ->
        {:error, Error.new(:permission_denied, "сначала подключитесь к звонку")}

      length(targets) > 50 or not Enum.all?(requested, &(&1 in ids)) ->
        {:error, Error.invalid("user_ids", "только другие участники группы")}

      true ->
        recipients =
          Enum.filter(requested, fn id ->
            Connections.of_user(state, id) == [] and not Map.has_key?(state.call.ringing, id) and
              Direct.Privacy.can_call?(actor, id)
          end)

        state =
          Enum.reduce(recipients, state, fn id, acc ->
            acc = start_ringing(acc, id)
            put_in(acc.call.callers[id], actor)
          end)

        {state, events} = refresh(state)
        {:ok, %{}, state, events}
    end
  end

  defp connected?(state, actor),
    do: Enum.any?(Connections.of_user(state, actor), &(not Map.get(&1, :reserved, false)))

  def record_group(%State{group: true} = state, actor) do
    if connected?(state, actor), do: record(state, state.participants[actor]), else: {state, []}
  end

  @doc """
  Позвонить собеседнику: звонок начинается, если не идёт, канал становится виден собеседнику.
  Тому, кто уже в голосе канала, не звенит.
  """
  @spec ring(State.t(), non_neg_integer()) ::
          {:ok, map(), State.t(), list()} | {:error, Error.t()}
  def ring(%State{} = state, actor) do
    with {:ok, me} <- participant(state, actor),
         :ok <- deliverable(actor, me.peer_id) do
      {state, shown} = Commands.reveal_pair(state, me)
      {state, written} = record(state, me)

      state =
        if Connections.of_user(state, me.peer_id) != [],
          do: state,
          else: start_ringing(state, me.peer_id)

      {state, events} = refresh(state)
      {:ok, %{}, state, shown ++ written ++ events}
    end
  end

  @region_interval 30_000

  @doc "Р419. Выбор общий для всех подключений и живёт только в этом звонке."
  def set_region(%State{} = state, actor, node_id, latencies) do
    with {:ok, _} <- participant(state, actor),
         true <- Enum.any?(Connections.of_user(state, actor), & &1.confirmed) do
      call = state.call
      now = System.monotonic_time(:millisecond)

      cond do
        call.voice_node == node_id ->
          {:ok, %{}, state, []}

        call.region_changed_at != nil and now - call.region_changed_at < @region_interval ->
          {:error,
           Error.new(:rate_limited, "регион звонка недавно изменился",
             reason: :too_frequent,
             rate_limit_scope: :channel,
             rate_limit_scope_id: state.channel_id,
             retry_after_ms: @region_interval - (now - call.region_changed_at)
           )}

        length(latencies) > 256 ->
          {:error, Error.invalid("node_latencies", "слишком много замеров")}

        true ->
          case Connections.change_region(state, Voice, state.channel_id, node_id, latencies) do
            {:ok, state} ->
              call = %{call | voice_node: node_id, region_changed_at: now}
              {state, events} = refresh(%{state | call: call})
              {:ok, %{}, state, events}

            {:error, :unavailable} ->
              {:error, Error.invalid("voice_node", "голосовой узел недоступен")}
          end
      end
    else
      false -> {:error, Error.new(:permission_denied, "нужно подключиться к звонку")}
      error -> error
    end
  end

  @doc "Перестать звонить участникам канала (`user_ids` пусто — себе): отказ или отмена вызова."
  @spec stop_ringing(State.t(), non_neg_integer(), [non_neg_integer()]) ::
          {:ok, map(), State.t(), list()} | {:error, Error.t()}
  def stop_ringing(%State{} = state, actor, user_ids) do
    with {:ok, _me} <- participant(state, actor) do
      targets = if user_ids == [], do: [actor], else: user_ids

      if Enum.all?(targets, &Map.has_key?(state.participants, &1)) do
        targets =
          if state.group,
            do:
              Enum.filter(
                targets,
                &(&1 == actor or (state.call && state.call.callers[&1] == actor))
              ),
            else: targets

        {state, events} = state |> stop(targets) |> refresh()
        {:ok, %{}, state, events}
      else
        {:error, Error.invalid("user_ids", "только участники канала")}
      end
    end
  end

  @doc "Вышло время вызова (`{:ring_timeout, человек, метка}` процессу канала)."
  @spec ring_timeout(State.t(), non_neg_integer(), reference()) :: {State.t(), list()}
  def ring_timeout(%State{call: %__MODULE__{ringing: ringing}} = state, user_id, token) do
    case ringing do
      %{^user_id => {^token, _timer}} -> state |> stop([user_id]) |> refresh()
      _ -> {state, []}
    end
  end

  def ring_timeout(state, _user_id, _token), do: {state, []}

  @doc """
  Свести звонок с голосом канала после любого изменения: вошедшим не звенит, кто в голосе —
  запомнить; события для рассылки — новое или конец.
  """
  @spec refresh(State.t()) :: {State.t(), list()}
  def refresh(%State{} = state) do
    state = if state.group, do: forget_blocked(state), else: state

    in_voice =
      for conn <- Connections.all(state),
          not state.group or not Map.get(conn, :reserved, false),
          do: conn.user_id

    call = state.call && stop_call(state.call, in_voice)

    call =
      if state.group && call do
        cancelled =
          for {id, caller} <- call.callers,
              not connected?(state, caller) or not Map.has_key?(state.participants, id),
              do: id

        stop_call(call, cancelled)
      else
        call
      end

    active? = in_voice != [] or (call != nil and map_size(call.ringing) > 0)

    cond do
      call == nil and not active? ->
        {state, []}

      not active? ->
        {%{state | call: nil}, finish(state, call) ++ [{:direct_call_ended, state.channel_id}]}

      true ->
        states = Voice.states(state)
        call = call || %__MODULE__{}
        call = %{call | joined: MapSet.union(call.joined, MapSet.new(states, & &1.user_id))}

        # После аварийного переезда прежний ручной выбор больше не действует.
        call =
          if state.voice.calls[state.channel_id] == call.voice_node,
            do: call,
            else: %{call | voice_node: 0}

        view = %{
          voice_node: call.voice_node,
          channel_id: state.channel_id,
          message_id: call.message_id,
          ringing: call.ringing |> Map.keys() |> Enum.sort(),
          voice_states: Enum.sort_by(states, & &1.connection_id)
        }

        if view == call.sent,
          do: {%{state | call: call}, []},
          else: {%{state | call: %{call | sent: view}}, [{:direct_call, view}]}
    end
  end

  @doc "Вид идущего звонка (`DirectCall`) или `nil`."
  @spec view(State.t()) :: map() | nil
  def view(%State{call: %__MODULE__{sent: sent}}), do: sent
  def view(_state), do: nil

  @doc "Идёт ли звонок: процесс канала не засыпает, пока идёт."
  @spec active?(State.t()) :: boolean()
  def active?(%State{call: call, voice: voice}), do: call != nil or not Connections.empty?(voice)

  # --- Запись в истории (Р284) ---

  # Первый вызов звонка — сообщение-звонок от звонящего; собеседнику — непрочитанное.
  defp record(%State{call: %__MODULE__{message_id: id}} = state, _me) when id != 0,
    do: {state, []}

  defp record(state, me) do
    channel_id = state.channel_id
    in_voice = state |> Voice.states() |> Enum.map(& &1.user_id) |> Enum.uniq()

    %{message: message, pts: pts, notified: notified} =
      Store.send!(
        %{
          channel_id: channel_id,
          author_id: me.user_id,
          content: "",
          kind: :call,
          call_participant_ids: in_voice
        },
        nil,
        if(state.group, do: %{}, else: Map.delete(state.participants, me.user_id))
      )

    call = state.call || %__MODULE__{}

    {%{state | call: %{call | message_id: message.id}},
     [
       {:message_created, message, pts, Commands.batch_people([message])},
       {:read_states_changed, channel_id,
        Map.put(notified, me.user_id, ReadStates.read_up_to(message.id))}
     ]}
  end

  # Звонок кончился: в записи — кто побывал в голосе и когда кончился.
  defp finish(_state, %__MODULE__{message_id: 0}), do: []

  defp finish(state, call) do
    channel_id = state.channel_id
    joined = call.joined |> MapSet.to_list() |> Enum.sort()

    case Store.fetch(channel_id, call.message_id) do
      {:ok, message} ->
        {:ok, {updated, pts, read}} =
          Repo.transaction(fn ->
            {updated, pts} = Store.set_call!(message, joined, DateTime.utc_now())

            {updated, pts,
             mark_read(
               channel_id,
               updated,
               Enum.filter(joined, &Map.has_key?(state.participants, &1))
             )}
          end)

        updated = Store.with_reactors(updated)

        [{:message_updated, updated, pts, Commands.batch_people([updated])}] ++
          if(read == [],
            do: [],
            else: [{:read_states_changed, channel_id, Map.new(read, &{&1, nil})}]
          )

      {:error, _} ->
        []
    end
  end

  # Побывавшим в звонке запись прочитана — если после неё в канале ничего не писали: прочитанное
  # сбрасывает и упоминания.
  defp mark_read(channel_id, message, joined) do
    readers = Enum.reject(joined, &(&1 == message.author_id))

    case Repo.get(ChannelState, channel_id) do
      %ChannelState{last_message_id: last} when last == message.id and readers != [] ->
        for user_id <- readers, do: ReadStates.mark_read!(nil, user_id, channel_id, message.id)
        readers

      _ ->
        []
    end
  end

  # --- Общее ---

  defp start_ringing(state, user_id) do
    call = stop_call(state.call || %__MODULE__{}, [user_id])
    token = make_ref()
    timer = Process.send_after(self(), {:ring_timeout, user_id, token}, ring_ms())
    %{state | call: %{call | ringing: Map.put(call.ringing, user_id, {token, timer})}}
  end

  defp forget_blocked(%{call: nil} = state), do: state

  defp forget_blocked(state) do
    targets = Map.keys(state.call.callers)
    connected = Enum.map(Connections.all(state), & &1.user_id)
    stop(state, Kitsulan.Relationships.blocked_call_targets(connected, targets))
  end

  def forget(%{call: nil} = state, _users), do: state

  def forget(state, users) do
    callers = for {target, actor} <- state.call.callers, actor in users, do: target
    stop(state, users ++ callers)
  end

  defp stop(%State{call: nil} = state, _user_ids), do: state
  defp stop(state, user_ids), do: %{state | call: stop_call(state.call, user_ids)}

  defp stop_call(call, user_ids) do
    {stopped, ringing} = Map.split(call.ringing, user_ids)
    for {_user, {_token, timer}} <- stopped, do: Process.cancel_timer(timer)
    %{call | ringing: ringing, callers: Map.drop(call.callers, user_ids)}
  end

  # Сколько звенит вызов: 30 с, как у Fluxer; тестам — короче (`:voice`, `ring_ms`).
  defp ring_ms,
    do: :kitsulan |> Application.get_env(:voice, []) |> Keyword.get(:ring_ms, @ring_ms)

  defp participant(state, user_id) do
    case state.participants[user_id] do
      nil -> {:error, Error.new(:not_found, "канал не найден")}
      me -> {:ok, me}
    end
  end

  defp deliverable(actor, peer_id) do
    if Direct.Privacy.can_call?(actor, peer_id),
      do: :ok,
      else: {:error, Direct.refusal(actor, peer_id, "этому человеку позвонить нельзя")}
  end
end
