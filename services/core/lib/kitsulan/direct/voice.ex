defmodule Kitsulan.Direct.Voice do
  @moduledoc """
  Голос личного канала (Р283) — место голоса (`Kitsulan.Voice.Place`): парный или групповой звонок в процессе
  канала. Жизнь подключения — общая с голосовыми каналами сообществ
  (`Kitsulan.Voice.Connections`); здесь — что решает личный канал:

  - **вход**: начать звонок можно с разрешения получателя. Ответить можно также
    на разрешённый вызов в обратную сторону (Р388, `Kitsulan.Direct.Privacy.can_call?/2`);
  - В группе подключается участник без блокировок с уже подключёнными. Настройки входящих ограничивают вызов.
  - **права в комнате**: всё — микрофон, камера, показ экрана со звуком; модераторов нет;
  - **кому видно**: участникам, которым канал виден, — через их PubSub `user:<id>`.

  Голосовое состояние сессии получают как `{:direct_voice_state, канал, вид}`: без соединения
  сессия запоминает канал, а не сообщество, и после `Resumed` берёт звонок заново.
  """

  @behaviour Kitsulan.Voice.Place

  alias Kitsulan.Direct.Privacy
  alias Kitsulan.Direct.State
  alias Kitsulan.Voice.Connections

  @doc "Кадр `UpdateVoiceState` с `guild_id` 0 от сессии участника."
  @spec update(State.t(), pid(), non_neg_integer(), Connections.frame()) ::
          {{:ok, :updated | {:server, map()} | {:reserved, map()}}
           | {:error, Kitsulan.Voice.reject()}, State.t()}
  def update(state, session, user_id, frame),
    do: Connections.update(state, __MODULE__, session, user_id, frame)

  @doc "Событие LiveKit, сверки или другого места (`Kitsulan.Voice`)."
  @spec event(State.t(), term()) :: State.t()
  def event(state, event), do: Connections.event(state, __MODULE__, event)

  @doc "Состав кластера сменился (Р343): подключения — владельцам учёта заново."
  def reclaim(state), do: Connections.reclaim(state, __MODULE__)

  @doc "Пересчитать подключения: блокировка или уход из общего сообщества закрывает звонок."
  @spec recheck(State.t()) :: State.t()
  def recheck(state), do: Connections.recheck(state, __MODULE__)

  @doc "Кто в голосе звонка: подтверждённые подключения."
  @spec states(State.t()) :: [map()]
  def states(state) do
    for conn <- Connections.all(state), conn.confirmed, do: view(state, conn)
  end

  # --- Место голоса ---

  @impl Kitsulan.Voice.Place
  def place(state), do: {:direct, state.channel_id}

  @impl Kitsulan.Voice.Place
  def enter(state, user_id, channel_id),
    do: if(admits?(state, user_id, channel_id), do: :ok, else: {:error, :permission_denied})

  # Подключений одного человека в звонке — как у Fluxer в личных (Р369).
  @connection_limit 5

  @impl Kitsulan.Voice.Place
  def connection_limit(_state, _channel_id), do: @connection_limit

  @impl Kitsulan.Voice.Place
  def admits?(state, user_id, channel_id) do
    case state.participants[user_id] do
      %{join_id: _} ->
        channel_id == state.channel_id and
          Kitsulan.Direct.GroupChat.current?(
            channel_id,
            user_id,
            state.participants[user_id].join_id
          ) and
          not Kitsulan.Relationships.blocks_group_addition?(
            Enum.map(Connections.all(state), & &1.user_id),
            [user_id]
          )

      %{peer_id: peer_id} ->
        # Ответ на разрешённый вызов не является новым исходящим звонком.
        answering =
          (state.call != nil and Map.has_key?(state.call.ringing, user_id)) or
            Connections.of_user(state, peer_id) != []

        channel_id == state.channel_id and
          (Privacy.can_call?(user_id, peer_id) or
             (answering and Privacy.can_call?(peer_id, user_id)))

      nil ->
        false
    end
  end

  @impl Kitsulan.Voice.Place
  def grant(_state, _user_id, _channel_id, _connection_id),
    do: %{sources: [:microphone, :camera, :screen_share, :screen_share_audio], subscribe: true}

  @impl Kitsulan.Voice.Place
  def view(_state, conn) do
    %{
      guild_id: 0,
      channel_id: conn.channel_id,
      user_id: conn.user_id,
      connection_id: conn.connection_id,
      mute: false,
      deaf: false,
      self_mute: conn.self_mute,
      self_deaf: conn.self_deaf,
      self_video: conn.self_video,
      self_stream: conn.self_stream,
      watching: conn.watching,
      suppress: false,
      user: conn.user,
      member: nil
    }
  end

  @impl Kitsulan.Voice.Place
  def visible?(state, viewer, channel_id),
    do: channel_id == state.channel_id and match?(%{visible: true}, state.participants[viewer])

  @doc "Звонок в личном шифруется всегда (Ш7д, Р326)."
  @impl Kitsulan.Voice.Place
  def e2ee?(_state, _channel_id), do: true

  @doc "Первый вход и аварийный переезд — автоматические. Ручная смена узла — в Call.set_region/4."
  @impl Kitsulan.Voice.Place
  def voice_node(_state, _channel_id), do: 0

  @impl Kitsulan.Voice.Place
  def channel?(state, channel_id), do: channel_id == state.channel_id

  @impl Kitsulan.Voice.Place
  def deliver(state, message_for) do
    for user_id <- Map.keys(state.participants), message = message_for.(user_id) do
      event = wrap(state, message)

      event =
        if state.group,
          do: {:group_event, state.channel_id, state.participants[user_id].join_id, event},
          else: event

      Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user_id}", event)
    end

    :ok
  end

  defp wrap(state, {:voice_state, view}), do: {:direct_voice_state, state.channel_id, view}
  defp wrap(_state, message), do: message
end
