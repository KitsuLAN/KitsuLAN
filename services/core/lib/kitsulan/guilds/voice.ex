defmodule Kitsulan.Guilds.Voice do
  @moduledoc """
  Голосовое состояние сообщества (Ш7, Р258) — в его процессе, без базы: кто в каком голосовом
  канале и с какими флагами. Функции здесь меняют `State` процесса сообщества и сами рассылают
  события сессиям; LiveKit вызывается в фоне (`Kitsulan.Voice.async/1`).

  **Подключение** (`state.voice`: id соединения → подключение) проходит два шага:
  1. Вход (`update/4`): права `view_channel` и `connect`, предел канала (Р261) и инстанса, одно
     подключение на человека (Р257). Ответ — токен LiveKit; подключение «ждёт подтверждения»
     30 с, его никому не видно.
  2. Вебхук `participant_joined` или сверка видят участника в комнате — подключение
     подтверждено, его видят все, кто видит канал.

  **Звонок живёт дольше ядра.** Обрыв шлюза сессии подключение не трогает. Ушёл из LiveKit сам
  (`participant_left`, обрыв сети) — подключение снято, но вернись он с тем же именем (LiveKit
  переподключает клиента сам) — его примут снова. После перезапуска ядра подключения
  восстанавливаются сверкой: участник с подписью ядра в атрибутах, у которого есть права, —
  наш. Закончило подключение ядро (выход, выбили, модератор отключил) — его имя 15 минут
  не принимается: так выгнанный не вернётся с продлённым LiveKit токеном.

  **Права на лету**: после каждой команды сообщества права подключений пересчитываются
  (`after_change/2`): изменились — `UpdateParticipant`, пропало право входа — отключение.

  **Сверка** (раз в 30 с, `Kitsulan.Voice`): расхождение исправляется, только если оно видно два
  прохода подряд — снимок LiveKit мог отстать от вебхуков.
  """

  alias Kitsulan.{Error, Repo, Snowflake}
  alias Kitsulan.Guilds.{Permissions, Snapshot, State}
  alias Kitsulan.Identity.User
  alias Kitsulan.Voice
  alias Kitsulan.Voice.LiveKit

  @pending_ms 30_000
  @ended_ms 15 * 60_000
  @mismatch_passes 2

  @typedoc "Кадр `UpdateVoiceState` в виде ядра."
  @type frame :: %{
          channel_id: non_neg_integer(),
          connection_id: non_neg_integer(),
          self_mute: boolean(),
          self_deaf: boolean(),
          self_video: boolean(),
          self_stream: boolean()
        }

  @type reject :: :permission_denied | :channel_full | :instance_full | :unavailable

  # --- От сессии ---

  @doc """
  Кадр `UpdateVoiceState` от сессии участника: вход, смена канала, флаги или выход. Ответ —
  `{:server, сведения}` (подключиться к LiveKit), `:updated` или отказ.
  """
  @spec update(State.t(), pid(), non_neg_integer(), frame()) ::
          {{:ok, :updated | {:server, map()}} | {:error, reject()}, State.t()}
  def update(state, session, user_id, frame) do
    existing = of_user(state, user_id)

    cond do
      frame.channel_id == 0 ->
        {{:ok, :updated}, leave(state, user_id, frame.connection_id)}

      match?(
        %{connection_id: id, channel_id: ch}
        when id == frame.connection_id and ch == frame.channel_id,
        existing
      ) ->
        {{:ok, :updated}, flags(state, existing, session, frame)}

      true ->
        enter(state, session, user_id, frame, existing)
    end
  end

  defp flags(state, conn, session, frame) do
    updated = %{conn | session: session} |> Map.merge(self_flags(frame))
    state = put(state, updated)

    if conn.confirmed and self_flags(conn) != self_flags(updated),
      do: broadcast(state, updated),
      else: state
  end

  defp self_flags(source),
    do: Map.take(source, [:self_mute, :self_deaf, :self_video, :self_stream])

  defp enter(state, session, user_id, frame, existing) do
    with :ok <- if(Voice.enabled?(), do: :ok, else: {:error, :unavailable}),
         {:ok, channel} <- voice_channel(state, frame.channel_id),
         mask = Permissions.in_channel(state, user_id, channel.id),
         :ok <- if(may_enter?(mask), do: :ok, else: {:error, :permission_denied}),
         :ok <- room_left(state, channel, user_id, mask) do
      case existing do
        # Своё подключение — в другой канал: то же соединение, новая комната.
        %{connection_id: id} = conn when id == frame.connection_id and id != 0 ->
          conn = Map.merge(%{conn | session: session}, self_flags(frame))
          {info, state} = relocate(state, conn, channel.id)
          {{:ok, {:server, info}}, state}

        _ ->
          join(state, session, user_id, channel, frame)
      end
    else
      {:error, reason} -> {{:error, reason}, state}
    end
  end

  defp join(state, session, user_id, channel, frame) do
    connection_id = Snowflake.next_id()

    case Voice.claim(user_id, state.guild.id, connection_id) do
      {:error, reason} ->
        {{:error, reason}, state}

      {:ok, previous} ->
        state = drop_previous(state, user_id, previous)

        conn =
          Map.merge(
            %{
              connection_id: connection_id,
              user_id: user_id,
              channel_id: channel.id,
              session: session,
              confirmed: false,
              grant: nil,
              shown: nil,
              user: nil,
              missing: 0
            },
            self_flags(frame)
          )

        Process.send_after(self(), {:voice_expire, connection_id}, @pending_ms)
        {info, conn} = server_info(state, conn)
        {{:ok, {:server, info}}, put(state, conn)}
    end
  end

  # Прежнее подключение человека: здесь — снять, в другом сообществе — попросить его процесс.
  defp drop_previous(state, user_id, previous) do
    state =
      case of_user(state, user_id) do
        nil -> state
        conn -> drop(state, conn.connection_id, :ended)
      end

    case previous do
      {guild_id, connection_id} when guild_id != state.guild.id ->
        Kitsulan.Guilds.Server.voice_event(guild_id, {:kick, user_id, connection_id})

      _ ->
        :ok
    end

    state
  end

  # Сменить комнату подключения: новый токен, старая комната — без него. Видно уже в новом канале.
  defp relocate(state, conn, channel_id) do
    old = conn.channel_id
    if old != channel_id, do: remove_from_livekit(state, conn)
    {info, moved} = server_info(state, %{conn | channel_id: channel_id, missing: 0})
    state = put(state, moved)

    state =
      if conn.confirmed and old != channel_id, do: broadcast_move(state, moved, old), else: state

    {info, state}
  end

  defp server_info(state, conn) do
    room = Voice.room(state.guild.id, conn.channel_id)
    identity = Voice.identity(conn.user_id, conn.connection_id)
    grant = grant(state, conn.user_id, conn.channel_id)

    token =
      LiveKit.join_token(
        room,
        identity,
        to_string(conn.user_id),
        grant,
        Voice.attributes(room, identity)
      )

    info = %{
      guild_id: state.guild.id,
      channel_id: conn.channel_id,
      connection_id: conn.connection_id,
      token: token,
      endpoint: LiveKit.public_url()
    }

    {info, %{conn | grant: grant}}
  end

  @doc "Выйти из голоса: подключение человека (`connection_id` 0 — любое его)."
  @spec leave(State.t(), non_neg_integer(), non_neg_integer()) :: State.t()
  def leave(state, user_id, connection_id) do
    case of_user(state, user_id) do
      %{connection_id: id} when connection_id in [0, id] -> drop(state, id, :ended)
      _ -> state
    end
  end

  # --- От LiveKit и сверки ---

  @doc "Событие LiveKit или сверки (`Kitsulan.Voice`)."
  @spec event(State.t(), term()) :: State.t()
  def event(state, {:joined, channel_id, participant}) do
    case state.voice[participant.connection_id] do
      %{user_id: user_id, channel_id: ^channel_id} = conn when user_id == participant.user_id ->
        confirm(state, conn)

      _ ->
        adopt(state, channel_id, participant)
    end
  end

  def event(state, {:left, channel_id, participant}) do
    case state.voice[participant.connection_id] do
      %{user_id: user_id, channel_id: ^channel_id} when user_id == participant.user_id ->
        drop(state, participant.connection_id, :gone)

      _ ->
        state
    end
  end

  def event(state, {:kick, user_id, connection_id}) do
    case state.voice[connection_id] do
      %{user_id: ^user_id} -> drop(state, connection_id, :ended)
      _ -> state
    end
  end

  # Не знаем, кто в голосе: снять из интерфейса, звонков не трогая.
  def event(state, :lost) do
    Enum.reduce(Map.keys(state.voice), %{state | voice_strays: %{}}, &drop(&2, &1, :gone))
  end

  def event(state, {:reconcile, channels}), do: reconcile(state, channels)

  def event(state, {:expire, connection_id}) do
    case state.voice[connection_id] do
      %{confirmed: false} -> drop(state, connection_id, :ended)
      _ -> state
    end
  end

  defp confirm(state, %{confirmed: true} = conn) do
    # Вошёл снова с тем же именем — с токеном, который LiveKit продлил со старыми правами.
    push_grant(state, conn, conn.grant)
    put(state, %{conn | missing: 0})
  end

  defp confirm(state, conn) do
    conn = %{conn | confirmed: true, missing: 0, user: Repo.get(User, conn.user_id)}
    broadcast(put(state, conn), conn)
  end

  # Участник, которого ядро не ждало: после перезапуска ядра, после обрыва в LiveKit. Свой —
  # принять, чужой или закончившийся — прочь.
  defp adopt(state, channel_id, participant) do
    with true <- participant.ours,
         false <- ended?(state, participant.connection_id),
         {:ok, channel} <- voice_channel(state, channel_id),
         true <- may_enter?(Permissions.in_channel(state, participant.user_id, channel.id)),
         {:ok, previous} <-
           Voice.claim(participant.user_id, state.guild.id, participant.connection_id) do
      state = drop_previous(state, participant.user_id, previous)

      conn = %{
        connection_id: participant.connection_id,
        user_id: participant.user_id,
        channel_id: channel.id,
        session: nil,
        confirmed: true,
        self_mute: participant.mic_muted,
        self_deaf: false,
        self_video: participant.video,
        self_stream: participant.stream,
        grant: grant(state, participant.user_id, channel.id),
        shown: nil,
        user: Repo.get(User, participant.user_id),
        missing: 0
      }

      push_grant(state, conn, conn.grant)
      broadcast(put(state, conn), conn)
    else
      _ ->
        room = Voice.room(state.guild.id, channel_id)
        Voice.async(fn -> LiveKit.remove_participant(room, participant.identity) end)
        state
    end
  end

  defp reconcile(state, channels) do
    seen =
      for {channel_id, participants} <- channels,
          p <- participants,
          into: %{},
          do: {{channel_id, p.connection_id}, {channel_id, p}}

    # Подтверждённые, которых нет в комнате, — снять на втором проходе подряд; ждущие, которые
    # уже в комнате, — подтвердить.
    state =
      Enum.reduce(Map.values(state.voice), state, fn conn, state ->
        present? = Map.has_key?(seen, {conn.channel_id, conn.connection_id})

        cond do
          present? and not conn.confirmed -> confirm(state, conn)
          present? -> put(state, %{conn | missing: 0})
          not conn.confirmed -> state
          conn.missing + 1 >= @mismatch_passes -> drop(state, conn.connection_id, :gone)
          true -> put(state, %{conn | missing: conn.missing + 1})
        end
      end)

    # Участники в комнатах, которых ядро не знает (или знает в другом канале), — на втором
    # проходе подряд: принять своего, остальных прочь.
    {strays, state} =
      Enum.reduce(seen, {%{}, state}, fn {key, {channel_id, p}}, {strays, state} ->
        known? = match?(%{channel_id: ^channel_id}, state.voice[p.connection_id])
        passes = Map.get(state.voice_strays, key, 0) + 1

        cond do
          known? -> {strays, state}
          passes >= @mismatch_passes -> {strays, stray(state, channel_id, p)}
          true -> {Map.put(strays, key, passes), state}
        end
      end)

    %{state | voice_strays: strays}
  end

  # Своё подключение в чужой комнате (не дошёл переход) — прочь только оттуда.
  defp stray(state, channel_id, participant) do
    if Map.has_key?(state.voice, participant.connection_id) do
      room = Voice.room(state.guild.id, channel_id)
      Voice.async(fn -> LiveKit.remove_participant(room, participant.identity) end)
      state
    else
      adopt(state, channel_id, participant)
    end
  end

  # --- Модерация (Р259) ---

  @doc """
  Перенести участника в другой голосовой канал или отключить (`channel_id` 0): нужно
  `move_members` там, где он сейчас; в новом канале у переносящего — `connect` и
  `move_members`. Предел канала перенос не держит — как в Discord.
  """
  @spec move(State.t(), non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, map(), State.t(), list()} | {:error, Error.t()}
  def move(state, actor, user_id, channel_id) do
    with %{} = conn <-
           of_user(state, user_id) || {:error, Error.new(:not_found, "участник не в голосе")},
         :ok <- require_in(state, actor, conn.channel_id, [:move_members]) do
      if channel_id == 0 do
        {:ok, %{}, drop(state, conn.connection_id, :ended), []}
      else
        with {:ok, channel} <- voice_channel(state, channel_id),
             :ok <- require_in(state, actor, channel.id, [:connect, :move_members]) do
          {info, state} = relocate(state, conn, channel.id)
          send_server(state, conn, info)
          {:ok, %{}, state, []}
        else
          {:error, %Error{}} = error -> error
          {:error, _} -> {:error, Error.invalid("channel_id", "это не голосовой канал")}
        end
      end
    end
  end

  defp require_in(state, actor, channel_id, permissions) do
    mask = Permissions.in_channel(state, actor, channel_id)

    if Enum.all?(permissions, &Permissions.has?(mask, &1)),
      do: :ok,
      else: {:error, Error.new(:permission_denied, "нет права переносить участников")}
  end

  # Новый токен — сессии, что вошла; её уже нет — всем сессиям человека.
  defp send_server(state, conn, info) do
    user_id = conn.user_id

    sessions =
      if is_pid(conn.session) and Process.alive?(conn.session),
        do: [conn.session],
        else: for({pid, ^user_id} <- state.sessions, do: pid)

    for pid <- sessions, do: send(pid, {:voice_server, info})
  end

  # --- После команд ---

  @doc """
  После команды сообщества: права подключений пересчитать. Пропало право входа, вышел или удалён
  канал — отключить; изменились права — `UpdateParticipant`; изменилось видимое (заглушён
  модератором, нет права говорить) — разослать.
  """
  @spec after_change(State.t(), State.t()) :: State.t()
  def after_change(_old, %State{voice: voice} = new) when map_size(voice) == 0, do: new

  def after_change(_old, new) do
    Enum.reduce(Map.values(new.voice), new, fn conn, state ->
      channel = state.channels[conn.channel_id]
      mask = Permissions.in_channel(state, conn.user_id, conn.channel_id)

      cond do
        channel == nil or channel.kind != :voice or not may_enter?(mask) ->
          drop(state, conn.connection_id, :ended)

        true ->
          grant = grant(state, conn.user_id, conn.channel_id)
          if conn.confirmed and grant != conn.grant, do: push_grant(state, conn, grant)
          conn = %{conn | grant: grant}
          state = put(state, conn)

          if conn.confirmed and shown(state, conn) != conn.shown,
            do: broadcast(state, conn),
            else: state
      end
    end)
  end

  defp push_grant(state, conn, grant) do
    room = Voice.room(state.guild.id, conn.channel_id)
    identity = Voice.identity(conn.user_id, conn.connection_id)
    Voice.async(fn -> LiveKit.update_participant(room, identity, grant) end)
  end

  # --- Снимок ---

  @doc "Кто в голосе в каналах, видимых участнику (для снимка сообщества)."
  @spec states_for(State.t(), non_neg_integer()) :: [map()]
  def states_for(state, viewer) do
    for {_id, conn} <- state.voice,
        conn.confirmed,
        Snapshot.visible?(state, viewer, conn.channel_id),
        do: view(state, conn)
  end

  # --- Общее ---

  @doc "Права участника в комнате канала: источники и подписка (Р256)."
  @spec grant(State.t(), non_neg_integer(), non_neg_integer()) :: LiveKit.grant()
  def grant(state, user_id, channel_id) do
    mask = Permissions.in_channel(state, user_id, channel_id)
    member = state.members[user_id]
    deaf = member != nil and member.voice_deaf
    mute = member != nil and member.voice_mute

    sources =
      if deaf do
        []
      else
        if(Permissions.has?(mask, :speak) and not mute, do: [:microphone], else: []) ++
          if(Permissions.has?(mask, :video), do: [:camera], else: []) ++
          if Permissions.has?(mask, :stream), do: [:screen_share, :screen_share_audio], else: []
      end

    %{sources: sources, subscribe: not deaf}
  end

  defp may_enter?(mask),
    do: Permissions.has?(mask, :view_channel) and Permissions.has?(mask, :connect)

  defp voice_channel(state, channel_id) do
    case state.channels[channel_id] do
      %{kind: :voice} = channel -> {:ok, channel}
      _ -> {:error, :permission_denied}
    end
  end

  # Предел канала (Р261); `move_members` его не держит — как в Discord.
  defp room_left(state, channel, user_id, mask) do
    inside =
      Enum.count(state.voice, fn {_id, conn} ->
        conn.channel_id == channel.id and conn.user_id != user_id
      end)

    if channel.user_limit > 0 and inside >= channel.user_limit and
         not Permissions.has?(mask, :move_members),
       do: {:error, :channel_full},
       else: :ok
  end

  defp of_user(state, user_id) do
    Enum.find_value(state.voice, fn {_id, conn} -> if conn.user_id == user_id, do: conn end)
  end

  defp put(state, conn), do: %{state | voice: Map.put(state.voice, conn.connection_id, conn)}

  # Снять подключение. `:ended` — закончило ядро: убрать из LiveKit, имя не принимать 15 минут;
  # `:gone` — LiveKit его уже не знает.
  defp drop(state, connection_id, how) do
    case Map.pop(state.voice, connection_id) do
      {nil, _} ->
        state

      {conn, rest} ->
        state = %{state | voice: rest}

        state =
          if how == :ended do
            remove_from_livekit(state, conn)
            now = System.monotonic_time(:millisecond)
            ended = state.voice_ended |> Map.reject(fn {_id, until} -> until < now end)
            %{state | voice_ended: Map.put(ended, connection_id, now + @ended_ms)}
          else
            state
          end

        Voice.release(conn.user_id, connection_id)
        if conn.confirmed, do: broadcast_left(state, conn, conn.channel_id)
        state
    end
  end

  defp ended?(state, connection_id) do
    case state.voice_ended[connection_id] do
      nil -> false
      until -> until >= System.monotonic_time(:millisecond)
    end
  end

  defp remove_from_livekit(state, conn) do
    room = Voice.room(state.guild.id, conn.channel_id)
    identity = Voice.identity(conn.user_id, conn.connection_id)
    Voice.async(fn -> LiveKit.remove_participant(room, identity) end)
  end

  # --- Рассылка ---

  # То, что видно другим, — чтобы `after_change` рассылал только изменения.
  defp shown(state, conn) do
    view = view(state, conn)
    {view.mute, view.deaf, view.suppress}
  end

  defp view(state, conn) do
    member = state.members[conn.user_id]
    mask = Permissions.in_channel(state, conn.user_id, conn.channel_id)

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
      suppress: not Permissions.has?(mask, :speak),
      user: conn.user,
      member: member
    }
  end

  # Разослать подключение и запомнить, что видно другим.
  defp broadcast(state, conn) do
    view = view(state, conn)
    send_to(state, &(&1 == conn.user_id or Snapshot.visible?(state, &1, conn.channel_id)), view)
    put(state, %{conn | shown: {view.mute, view.deaf, view.suppress}})
  end

  defp broadcast_left(state, conn, channel_id) do
    left = %{view(state, conn) | channel_id: 0, user: nil, member: nil}

    # Канала уже нет — сказать всем: по самому уходу ничего не узнать.
    visible =
      if Map.has_key?(state.channels, channel_id),
        do: &(&1 == conn.user_id or Snapshot.visible?(state, &1, channel_id)),
        else: fn _ -> true end

    send_to(state, visible, left)
  end

  defp broadcast_move(state, conn, old_channel) do
    view = view(state, conn)
    left = %{view | channel_id: 0, user: nil, member: nil}

    for {pid, viewer} <- state.sessions do
      cond do
        viewer == conn.user_id or Snapshot.visible?(state, viewer, conn.channel_id) ->
          send(pid, {:voice_state, view})

        Snapshot.visible?(state, viewer, old_channel) ->
          send(pid, {:voice_state, left})

        true ->
          :ok
      end
    end

    put(state, %{conn | shown: {view.mute, view.deaf, view.suppress}})
  end

  defp send_to(state, visible?, view) do
    for {pid, viewer} <- state.sessions, visible?.(viewer), do: send(pid, {:voice_state, view})
  end
end
