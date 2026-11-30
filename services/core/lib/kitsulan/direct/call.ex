defmodule Kitsulan.Direct.Call do
  @moduledoc """
  Звонок в личном канале (Р283) — в процессе канала, без базы, как голос (Р258). Звонок идёт,
  пока кто-то в голосе канала (`Kitsulan.Direct.Voice`) или кому-то звонят; кончается, когда
  из голоса ушёл последний и никому не звонят.

  **Вызов** (`ring/2`) звенит собеседнику 30 секунд на всех его устройствах — как у Fluxer, с
  таймером на каждого вызываемого. Звенеть перестаёт, когда он вошёл в голос, отказался или
  звонящий отменил вызов (`stop_ringing/3`), или вышло время. Отказ звонка не кончает: кто в
  голосе, тот остаётся. Занятому (он в голосе в другом месте) звенит так же — клиент не играет
  звук сам. Звонить можно тому, кому можно писать (Р285).

  **Что видят участники** — `DirectCall` (`view/1`): кому звонят и кто в голосе. После каждого
  изменения процесс канала вызывает `refresh/1` и рассылает события, которые тот вернул: новое —
  `{:direct_call, вид}`, конец — `{:direct_call_ended, канал}`.

  **Запись в истории** (Р284) — сообщение-звонок: создаётся при первом вызове (вход в голос без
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
          ringing: %{non_neg_integer() => {reference(), reference()}},
          message_id: non_neg_integer(),
          joined: MapSet.t(non_neg_integer()),
          sent: map() | nil
        }
  defstruct ringing: %{}, message_id: 0, joined: MapSet.new(), sent: nil

  @doc """
  Позвонить собеседнику: звонок начинается, если не идёт, канал становится виден собеседнику.
  Тому, кто уже в голосе канала, не звенит.
  """
  @spec ring(State.t(), non_neg_integer()) ::
          {:ok, map(), State.t(), list()} | {:error, Error.t()}
  def ring(%State{} = state, actor) do
    with {:ok, me} <- participant(state, actor),
         :ok <- deliverable(actor, me.peer_id) do
      {state, shown} = Commands.reveal_peer(state, state.participants[me.peer_id])
      {state, written} = record(state, me)

      state =
        if Connections.of_user(state, me.peer_id),
          do: state,
          else: start_ringing(state, me.peer_id)

      {state, events} = refresh(state)
      {:ok, %{}, state, shown ++ written ++ events}
    end
  end

  @doc "Перестать звонить участникам канала (`user_ids` пусто — себе): отказ или отмена вызова."
  @spec stop_ringing(State.t(), non_neg_integer(), [non_neg_integer()]) ::
          {:ok, map(), State.t(), list()} | {:error, Error.t()}
  def stop_ringing(%State{} = state, actor, user_ids) do
    with {:ok, _me} <- participant(state, actor) do
      targets = if user_ids == [], do: [actor], else: user_ids

      if Enum.all?(targets, &Map.has_key?(state.participants, &1)) do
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
    in_voice = for conn <- Connections.all(state), do: conn.user_id
    call = state.call && stop_call(state.call, in_voice)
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

        view = %{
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
    peer = state.participants[me.peer_id]
    channel_id = state.channel_id
    in_voice = state |> Voice.states() |> Enum.map(& &1.user_id) |> Enum.uniq()

    {:ok, {message, pts}} =
      Repo.transaction(fn ->
        {message, pts} =
          Store.insert!(%{
            channel_id: channel_id,
            author_id: me.user_id,
            content: "",
            kind: :call,
            call_participant_ids: in_voice
          })

        ReadStates.mark_read!(nil, me.user_id, channel_id, message.id)
        ReadStates.add_mention!(nil, %{peer.user_id => peer.joined_at}, channel_id)
        {message, pts}
      end)

    call = state.call || %__MODULE__{}

    {%{state | call: %{call | message_id: message.id}},
     [
       {:message_created, message, pts, Commands.batch_people([message])},
       {:read_states_changed, channel_id, [me.user_id, peer.user_id]}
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
            {updated, pts, mark_read(channel_id, updated, joined)}
          end)

        updated = Store.with_reactors(updated)

        [{:message_updated, updated, pts, Commands.batch_people([updated])}] ++
          if(read == [], do: [], else: [{:read_states_changed, channel_id, read}])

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

  defp stop(%State{call: nil} = state, _user_ids), do: state
  defp stop(state, user_ids), do: %{state | call: stop_call(state.call, user_ids)}

  defp stop_call(call, user_ids) do
    {stopped, ringing} = Map.split(call.ringing, user_ids)
    for {_user, {_token, timer}} <- stopped, do: Process.cancel_timer(timer)
    %{call | ringing: ringing}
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
    if Direct.deliverable?(actor, peer_id),
      do: :ok,
      else: {:error, Error.new(:permission_denied, "этому человеку позвонить нельзя")}
  end
end
