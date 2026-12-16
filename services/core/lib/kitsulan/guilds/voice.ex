defmodule Kitsulan.Guilds.Voice do
  @moduledoc """
  Голос сообщества (Ш7, Р258) — место голоса (`Kitsulan.Voice.Place`): голосовые каналы в
  процессе сообщества. Жизнь подключения — вход, подтверждение, сверка — общая со звонками в
  личных каналах (`Kitsulan.Voice.Connections`); здесь — что решает сообщество:

  - **вход**: права `view_channel` и `connect`, предел людей в канале (Р261); `move_members` его не
    держит — как в Discord; подключений одного человека в канале — до
    `Channel.voice_connection_limit` (Р369);
  - **права в комнате** (Р256): микрофон — с `speak`, камера — с `video`, показ экрана — со
    `stream`; заглушён и оглушён модератором — у участника;
  - **права на лету**: после каждой команды сообщества права подключений пересчитываются
    (`after_change/2`): изменились — `UpdateParticipant`, пропало право входа — отключение;
  - **кому видно**: тем, кто видит канал, — через подписанные сессии;
  - **модерация** (Р259): перенос и отключение — одного подключения или всех подключений человека
    (Р369).
  """

  @behaviour Kitsulan.Voice.Place

  alias Kitsulan.Error
  alias Kitsulan.Guilds.{Broadcast, BroadcastLimits, Permissions, Snapshot, Stage, State}
  alias Kitsulan.Voice.Connections

  @type reject :: Kitsulan.Voice.reject()

  # --- От сессии и LiveKit ---

  @doc """
  Кадр `UpdateVoiceState` от сессии участника: вход, смена канала, флаги или выход. Ответ —
  `{:server, сведения}` (подключиться к LiveKit), `{:reserved, сведения}` (вход в зашифрованный
  звонок, Р369), `:updated` или отказ.
  """
  @spec update(State.t(), pid(), non_neg_integer(), Connections.frame()) ::
          {{:ok, :updated | {:server, map()} | {:reserved, map()}} | {:error, reject()},
           State.t()}
  def update(state, session, user_id, frame) do
    {reply, state} = Connections.update(state, __MODULE__, session, user_id, frame)
    {reply, Stage.prune(state)}
  end

  @doc "Событие LiveKit, сверки или другого места (`Kitsulan.Voice`)."
  @spec event(State.t(), term()) :: State.t()
  def event(state, event), do: Connections.event(state, __MODULE__, event) |> Stage.prune()

  @doc "Состав кластера сменился (Р343): подключения — владельцам учёта заново."
  def reclaim(state), do: Connections.reclaim(state, __MODULE__)

  # --- Модерация (Р259) ---

  @doc """
  Перенести участника в другой голосовой канал или отключить (`channel_id` 0): одно его
  подключение (`connection_id`) или все его подключения в сообществе (0, Р369). Нужно
  `move_members` там, где подключение сейчас; в новом канале у переносящего — `connect` и
  `move_members`. Пределы канала перенос не держит — как в Discord.
  """
  @spec move(State.t(), non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, map(), State.t(), list()} | {:error, Error.t()}
  def move(state, actor, user_id, channel_id), do: move(state, actor, user_id, channel_id, 0)

  @spec move(
          State.t(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer()
        ) :: {:ok, map(), State.t(), list()} | {:error, Error.t()}
  def move(state, actor, user_id, channel_id, connection_id) do
    targets = targets(state, user_id, connection_id)

    with :ok <-
           if(targets == [],
             do: {:error, Error.new(:not_found, "участник не в голосе")},
             else: :ok
           ),
         :ok <- each_ok(targets, &require_in(state, actor, &1.channel_id, [:move_members])) do
      if channel_id == 0 do
        state =
          Enum.reduce(targets, state, &Connections.disconnect(&2, __MODULE__, &1.connection_id))

        {:ok, %{}, state, []}
      else
        with {:ok, channel} <- voice_channel(state, channel_id),
             :ok <- require_in(state, actor, channel.id, [:connect, :move_members]),
             :ok <- check_stage_move(state, channel, user_id, targets) do
          state = Enum.reduce(targets, state, &Connections.move(&2, __MODULE__, &1, channel.id))
          {:ok, %{}, state, []}
        else
          {:error, %Error{}} = error -> error
          {:error, _} -> {:error, Error.invalid("channel_id", "это не голосовой канал")}
        end
      end
    end
  end

  defp check_stage_move(_state, %{kind: :broadcast}, _, _),
    do: {:error, Error.invalid("channel_id", "на стрим входят самостоятельно")}

  defp check_stage_move(state, %{kind: :stage, id: id}, user, targets) do
    others =
      Connections.of_user(state, user)
      |> Enum.filter(&(&1.channel_id == id and &1 not in targets))

    if length(targets) + length(others) > 1,
      do: {:error, Error.invalid("connection_id", "на трибуне доступно одно подключение")},
      else: :ok
  end

  defp check_stage_move(_, _, _, _), do: :ok

  # Подключения участника, которые видны: удержанные для входа (Р369) ещё не в голосе.
  defp targets(state, user_id, connection_id) do
    for conn <- Connections.of_user(state, user_id),
        not Map.get(conn, :reserved, false),
        connection_id in [0, conn.connection_id],
        do: conn
  end

  defp each_ok(items, check) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case check.(item) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp require_in(state, actor, channel_id, permissions) do
    mask = Permissions.in_channel(state, actor, channel_id)

    if Enum.all?(permissions, &Permissions.has?(mask, &1)),
      do: :ok,
      else: {:error, Error.new(:permission_denied, "нет права переносить участников")}
  end

  # --- После команд ---

  @doc """
  После команды сообщества: права подключений пересчитать. Пропало право входа, вышел или удалён
  канал — отключить; изменились права — `UpdateParticipant`; изменилось видимое (заглушён
  модератором, нет права говорить) — разослать.
  """
  @spec after_change(State.t(), State.t()) :: State.t()
  def after_change(_old, new),
    do: new |> Stage.prune() |> Connections.recheck(__MODULE__) |> Stage.prune()

  # --- Снимок ---

  @doc """
  В каком голосовом канале подключение участника (`connection_id`; 0 — первое из его подключений)
  сейчас; не в голосе — nil (журнал действий, Р363).
  """
  @spec channel_of(State.t(), non_neg_integer(), non_neg_integer()) :: non_neg_integer() | nil
  def channel_of(state, user_id, connection_id \\ 0) do
    case targets(state, user_id, connection_id) do
      [] -> nil
      [conn | _] -> conn.channel_id
    end
  end

  @doc "Кто в голосе в каналах, видимых участнику (для снимка сообщества)."
  @spec states_for(State.t(), non_neg_integer()) :: [map()]
  def states_for(state, viewer), do: Connections.states_for(state, __MODULE__, viewer)

  # --- Место голоса ---

  @impl Kitsulan.Voice.Place
  def place(state), do: {:guild, state.guild.id}

  @impl Kitsulan.Voice.Place
  def enter(state, user_id, channel_id) do
    with {:ok, channel} <- voice_channel(state, channel_id),
         mask = Permissions.in_channel(state, user_id, channel.id),
         :ok <-
           if(may_enter?(mask) and not Broadcast.excluded?(state, channel_id, user_id),
             do: :ok,
             else: {:error, :permission_denied}
           ) do
      room_left(state, channel, user_id, mask)
    end
  end

  @doc "Предел подключений одного человека в канале (`Channel.voice_connection_limit`, Р369)."
  @impl Kitsulan.Voice.Place
  def connection_limit(state, channel_id) do
    case state.channels[channel_id] do
      %{kind: kind} when kind in [:stage, :broadcast] -> 1
      %{voice_connection_limit: limit} when is_integer(limit) and limit > 0 -> limit
      _ -> Kitsulan.Guilds.Channel.default_voice_connection_limit()
    end
  end

  @impl Kitsulan.Voice.Place
  def admits?(state, user_id, channel_id) do
    match?({:ok, _}, voice_channel(state, channel_id)) and
      not Broadcast.excluded?(state, channel_id, user_id) and
      may_enter?(Permissions.in_channel(state, user_id, channel_id))
  end

  @doc "Права участника в комнате канала: источники и подписка (Р256)."
  @impl Kitsulan.Voice.Place
  def grant(state, user_id, channel_id, id) do
    listener =
      match?(%{kind: kind} when kind in [:stage, :broadcast], state.channels[channel_id]) and
        Stage.role(state, channel_id, id) != {:speaker, 0}

    mask = Permissions.in_channel(state, user_id, channel_id)
    member = state.members[user_id]
    deaf = member != nil and member.voice_deaf
    mute = member != nil and member.voice_mute

    sources =
      if deaf or listener do
        []
      else
        if(Permissions.has?(mask, :speak) and not mute, do: [:microphone], else: []) ++
          if(Permissions.has?(mask, :video), do: [:camera], else: []) ++
          if Permissions.has?(mask, :stream), do: [:screen_share, :screen_share_audio], else: []
      end

    if Broadcast.channel?(state, channel_id) do
      %{sources: sources, subscribe: not deaf, data: not listener}
    else
      %{sources: sources, subscribe: not deaf}
    end
  end

  @impl Kitsulan.Voice.Place
  def view(state, conn) do
    member = state.members[conn.user_id]
    mask = Permissions.in_channel(state, conn.user_id, conn.channel_id)

    stage_channel =
      match?(%{kind: kind} when kind in [:stage, :broadcast], state.channels[conn.channel_id])

    stage = state.voice.stages[conn.channel_id]
    {role, stamp} = Stage.role(state, conn.channel_id, conn.connection_id)

    %{
      guild_id: state.guild.id,
      channel_id: conn.channel_id,
      user_id: conn.user_id,
      connection_id: conn.connection_id,
      mute: member != nil and member.voice_mute,
      deaf: member != nil and member.voice_deaf,
      self_mute: conn.self_mute,
      self_deaf: conn.self_deaf,
      self_video: conn.self_video,
      self_stream: conn.self_stream,
      watching: conn.watching,
      stage_id:
        if(stage_channel,
          do: if(stage, do: stage.id, else: 0)
        ),
      stage_topic: if(stage, do: stage.topic, else: ""),
      request_to_speak_ms: stamp,
      suppress:
        if(stage_channel,
          do: role not in [:invite, :speaker],
          else: not Permissions.has?(mask, :speak)
        ),
      user: conn.user,
      member: member
    }
  end

  @impl Kitsulan.Voice.Place
  def visible?(state, viewer, channel_id), do: Snapshot.visible?(state, viewer, channel_id)

  @doc "Флаг голосового канала (`Channel.e2ee`, Ш7д)."
  @impl Kitsulan.Voice.Place
  def e2ee?(state, channel_id), do: match?(%{e2ee: true}, state.channels[channel_id])

  @doc "Узел голосового канала (`Channel.voice_node`, Р341)."
  @impl Kitsulan.Voice.Place
  def voice_node(state, channel_id) do
    case state.channels[channel_id] do
      %{voice_node_id: node_id} when is_integer(node_id) -> node_id
      _ -> 0
    end
  end

  @impl Kitsulan.Voice.Place
  def channel?(state, channel_id), do: Map.has_key?(state.channels, channel_id)

  @impl Kitsulan.Voice.Place
  def deliver(state, message_for) do
    for {pid, viewer} <- state.sessions, message = message_for.(viewer), do: send(pid, message)
    :ok
  end

  # --- Общее ---

  defp may_enter?(mask),
    do: Permissions.has?(mask, :view_channel) and Permissions.has?(mask, :connect)

  defp voice_channel(state, channel_id) do
    case state.channels[channel_id] do
      %{kind: kind} = channel when kind in [:voice, :stage, :broadcast] -> {:ok, channel}
      _ -> {:error, :permission_denied}
    end
  end

  # Предел канала (Р261); `move_members` его не держит — как в Discord.
  defp room_left(state, channel, user_id, mask) do
    inside = Connections.count_in(state, channel.id, user_id)

    cond do
      channel.kind == :broadcast and
          not BroadcastLimits.admits?(state, channel.id, user_id, fn uid ->
            Permissions.has?(Permissions.in_channel(state, uid, channel.id), :host_broadcast)
          end) ->
        {:error, :channel_full}

      channel.user_limit > 0 and inside >= channel.user_limit and
          not Permissions.has?(mask, :move_members) ->
        {:error, :channel_full}

      true ->
        :ok
    end
  end
end
