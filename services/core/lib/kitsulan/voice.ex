defmodule Kitsulan.Voice do
  @moduledoc """
  Голос инстанса (Ш7, `docs/REVIEW_voice.md`). Голосовое состояние живёт в процессах мест
  (Р258, `Kitsulan.Voice.Place`): голосовой канал — в процессе сообщества, звонок в личном канале
  (Р283) — в процессе этого канала. Здесь — то, что выше одного места:

  - **Одно подключение на человека** (Р257): кто где в голосе — `claim/3`; новый вход выбивает
    прежний, где бы тот ни был. Здесь же — предел людей в голосе на инстанс (Р261).
  - **Сверка с LiveKit** раз в 30 с поверх вебхуков (Р128): комнаты и участники — процессам
    мест, они сравнивают со своим состоянием. Три неудачи подряд — голосовое состояние
    сбрасывается; сами звонки в LiveKit при этом не трогаются: звонок живёт дольше ядра.
  - **Вебхуки** LiveKit — процессу места по имени комнаты; видео сверх потолков инстанса (Р323) —
    участника прочь из комнаты (Р339).
  - **Имена:** комната — `kl-<ключ инстанса>-<сообщество>-<канал>` (Р128; личный канал —
    сообщество 0), участник — `user_<человек>_<соединение>`: этот вид разбирает клиент Fluxer.
    В атрибутах участника — подпись ядра (`kitsulan_proof`): по ней после перезапуска ядро узнаёт
    свои подключения.
  """

  use GenServer

  require Logger

  alias Kitsulan.Guilds.Server
  alias Kitsulan.Voice.{Keys, LiveKit}

  @typedoc "Место голоса: сообщество или личный канал (`Kitsulan.Voice.Place`)."
  @type place :: {:guild, non_neg_integer()} | {:direct, non_neg_integer()}

  @typedoc "Отказ во входе."
  @type reject ::
          :permission_denied
          | :channel_full
          | :instance_full
          | :unavailable
          | :e2e_required
          | :e2e_stale

  @proof "kitsulan_proof"
  @max_failures 3
  @default_bitrate 64_000
  @min_bitrate 8_000

  def start_link(_), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  # --- Настройки ---

  @doc "Голос включён: LiveKit настроен."
  defdelegate enabled?, to: LiveKit

  @doc "Верхний предел битрейта голосового канала, бит/с — настройка инстанса (Р261, Р323)."
  @spec max_bitrate() :: pos_integer()
  def max_bitrate, do: Kitsulan.Instance.settings().max_voice_bitrate

  @doc "Сколько людей в голосе на сервере (Р261, Р323); 0 — без предела."
  @spec max_participants() :: non_neg_integer()
  def max_participants, do: Kitsulan.Instance.settings().max_voice_participants

  @doc "Нижний предел битрейта, бит/с."
  def min_bitrate, do: @min_bitrate

  @doc "Битрейт канала: свой или по умолчанию инстанса, не выше предела."
  @spec bitrate(Kitsulan.Guilds.Channel.t()) :: pos_integer()
  def bitrate(%{bitrate: bitrate}) when is_integer(bitrate) and bitrate > 0,
    do: min(bitrate, max_bitrate())

  def bitrate(_channel), do: min(config(:default_bitrate) || @default_bitrate, max_bitrate())

  defp config(key), do: :kitsulan |> Application.get_env(:voice, []) |> Keyword.get(key)

  # --- Имена ---

  @doc "Имя комнаты голосового канала места (Р128)."
  @spec room(place(), non_neg_integer()) :: String.t()
  def room(place, channel_id), do: "#{room_prefix()}#{guild_id(place)}-#{channel_id}"

  @doc "Сообщество места для контракта: у личного канала — 0."
  @spec guild_id(place()) :: non_neg_integer()
  def guild_id({:guild, guild_id}), do: guild_id
  def guild_id({:direct, _channel_id}), do: 0

  @doc "Комната этого инстанса → `{место, канал}`."
  @spec parse_room(String.t()) :: {:ok, place(), non_neg_integer()} | :error
  def parse_room(name) when is_binary(name) do
    with rest when is_binary(rest) <- strip(name, room_prefix()),
         [guild, channel] <- String.split(rest, "-"),
         {guild_id, ""} <- Integer.parse(guild),
         {channel_id, ""} <- Integer.parse(channel),
         {:ok, place} <- place_of(guild_id, channel_id) do
      {:ok, place, channel_id}
    else
      _ -> :error
    end
  end

  def parse_room(_), do: :error

  defp room_prefix do
    "kl-" <>
      (Kitsulan.Instance.Key.public_key() |> Base.encode16(case: :lower) |> binary_part(0, 16)) <>
      "-"
  end

  # Сообщество 0 — личный канал (Р283).
  defp place_of(0, channel_id), do: {:ok, {:direct, channel_id}}
  defp place_of(guild_id, _channel_id), do: {:ok, {:guild, guild_id}}

  defp strip(name, prefix) do
    if String.starts_with?(name, prefix),
      do: binary_part(name, byte_size(prefix), byte_size(name) - byte_size(prefix))
  end

  @doc "Имя участника LiveKit: его разбирает клиент Fluxer (`^user_(\\d+)_(.+)$`)."
  @spec identity(non_neg_integer(), non_neg_integer()) :: String.t()
  def identity(user_id, connection_id), do: "user_#{user_id}_#{connection_id}"

  @spec parse_identity(String.t()) :: {:ok, non_neg_integer(), non_neg_integer()} | :error
  def parse_identity("user_" <> rest) do
    with [user, connection] <- String.split(rest, "_"),
         {user_id, ""} <- Integer.parse(user),
         {connection_id, ""} <- Integer.parse(connection) do
      {:ok, user_id, connection_id}
    else
      _ -> :error
    end
  end

  def parse_identity(_), do: :error

  @doc "Атрибуты токена: подпись ядра для этой комнаты и этого участника."
  @spec attributes(String.t(), String.t()) :: %{String.t() => String.t()}
  def attributes(room, identity), do: %{@proof => proof(room, identity)}

  defp proof(room, identity) do
    {_key, secret} = Keys.get()

    :crypto.mac(:hmac, :sha256, secret, "voice|" <> room <> "|" <> identity)
    |> binary_part(0, 16)
    |> Base.url_encode64(padding: false)
  end

  @doc """
  Участник LiveKit (из вебхука или `ListParticipants`) в виде ядра: человек, соединение, наша ли
  подпись и что он сейчас публикует. Не наш вид имени — `:error`.
  """
  @spec participant(String.t(), map()) :: {:ok, map()} | :error
  def participant(room, %{"identity" => identity} = participant) do
    with {:ok, user_id, connection_id} <- parse_identity(identity) do
      attributes = participant["attributes"] || %{}
      tracks = participant["tracks"] || []

      {:ok,
       %{
         identity: identity,
         user_id: user_id,
         connection_id: connection_id,
         ours:
           is_binary(attributes[@proof]) and
             Plug.Crypto.secure_compare(attributes[@proof], proof(room, identity)),
         mic_muted: not Enum.any?(tracks, &(source(&1) == :microphone and not &1["muted"])),
         video: Enum.any?(tracks, &(source(&1) == :camera)),
         stream: Enum.any?(tracks, &(source(&1) == :screen_share))
       }}
    end
  end

  def participant(_room, _participant), do: :error

  # Перечисление TrackSource — строкой или числом, как его отдаст JSON.
  defp source(%{"source" => source}) when source in ["CAMERA", 1], do: :camera
  defp source(%{"source" => source}) when source in ["MICROPHONE", 2], do: :microphone
  defp source(%{"source" => source}) when source in ["SCREEN_SHARE", 3], do: :screen_share

  defp source(%{"source" => source}) when source in ["SCREEN_SHARE_AUDIO", 4],
    do: :screen_share_audio

  defp source(_), do: :unknown

  # --- Вызовы LiveKit в фоне ---

  @doc "Вызвать LiveKit в фоне: процесс сообщества не ждёт сети."
  @spec async((-> term())) :: :ok
  def async(fun) do
    {:ok, _} = Task.Supervisor.start_child(Kitsulan.Voice.Tasks, fun)
    :ok
  end

  # --- Одно подключение на человека (Р257) ---

  @doc """
  Человек входит в голос в месте `place` соединением `connection_id`. Ответ — прежнее
  подключение человека (его выбивает вызывающий) или `nil`; на инстансе уже предел людей —
  `{:error, :instance_full}`.
  """
  @spec claim(non_neg_integer(), place(), non_neg_integer()) ::
          {:ok, {place(), non_neg_integer()} | nil} | {:error, :instance_full}
  def claim(user_id, place, connection_id),
    # Предел берёт вызывающий (процесс места): процесс учёта не ходит в базу.
    do: GenServer.call(__MODULE__, {:claim, user_id, place, connection_id, max_participants()})

  @doc "Сколько людей в голосе на инстансе (метрики, Р339)."
  @spec participants() :: non_neg_integer()
  def participants, do: GenServer.call(__MODULE__, :participants)

  @doc "Где человек в голосе: `{место, соединение}` или `nil`."
  @spec claimed(non_neg_integer()) :: {place(), non_neg_integer()} | nil
  def claimed(user_id), do: GenServer.call(__MODULE__, {:claimed, user_id})

  @doc "Подключение закончилось; другое, новее, не трогается."
  @spec release(non_neg_integer(), non_neg_integer()) :: :ok
  def release(user_id, connection_id),
    do: GenServer.cast(__MODULE__, {:release, user_id, connection_id})

  @doc "Сверить сейчас (тесты и первый проход после старта)."
  def reconcile_now, do: send(__MODULE__, :reconcile)

  # --- Вебхук ---

  @doc """
  Событие голоса процессу места: от LiveKit, сверки или другого места (`{:kick, …}`). Процесса
  места нет и не будет — `:not_found`.
  """
  @spec event(place(), term()) :: :ok | :not_found
  def event({:guild, guild_id}, event), do: Server.voice_event(guild_id, event)

  def event({:direct, channel_id}, event),
    do: Kitsulan.Direct.Server.voice_event(channel_id, event)

  @doc """
  Кадр своего показа экрана для превью (Ш7г) — процессу места: сообщество (`guild_id` > 0) или звонок
  в личном канале (`guild_id` 0).
  """
  @spec put_preview(map(), non_neg_integer(), binary()) :: :ok | {:error, Kitsulan.Error.t()}
  def put_preview(%{guild_id: guild_id, channel_id: channel_id} = ref, user_id, image) do
    command = fn state ->
      with {:ok, state} <-
             Kitsulan.Voice.Connections.put_preview(state, user_id, ref.connection_id, image),
           do: {:ok, :ok, state, []}
    end

    with {:ok, :ok} <- run_place(guild_id, channel_id, command), do: :ok
  end

  @doc "Превью показа экрана для `viewer` (Ш7г): `{JPEG, мс Unix}`."
  @spec preview(map(), non_neg_integer()) ::
          {:ok, {binary(), integer()}} | {:error, Kitsulan.Error.t()}
  def preview(%{guild_id: guild_id, channel_id: channel_id} = ref, viewer) do
    place = if guild_id == 0, do: Kitsulan.Direct.Voice, else: Kitsulan.Guilds.Voice

    command = fn state ->
      with {:ok, preview} <-
             Kitsulan.Voice.Connections.preview(state, place, viewer, ref.connection_id),
           do: {:ok, preview, state, []}
    end

    run_place(guild_id, channel_id, command)
  end

  # --- Журнал зашифрованного звонка (Ш7д, `Kitsulan.Voice.E2E`) ---

  @doc "Журнал звонка для `viewer` (`GetCallChain`)."
  @spec call_chain(map(), non_neg_integer(), integer(), integer()) ::
          {:ok, map()} | {:error, Kitsulan.Error.t()}
  def call_chain(
        %{guild_id: guild_id, channel_id: channel_id},
        viewer,
        from_height,
        from_broadcast
      ) do
    place = place_module(guild_id)

    run_place(guild_id, channel_id, fn state ->
      with {:ok, view} <-
             Kitsulan.Voice.E2E.view(
               state,
               place,
               viewer,
               channel_id,
               from_height,
               from_broadcast
             ),
           do: {:ok, view, state, []}
    end)
  end

  @doc "Блок журнала от того, кто уже в звонке (`ApplyCallBlock`)."
  @spec apply_call_block(map(), non_neg_integer(), binary()) :: :ok | {:error, Kitsulan.Error.t()}
  def apply_call_block(%{guild_id: guild_id, channel_id: channel_id}, user_id, block) do
    place = place_module(guild_id)

    command = fn state ->
      with {:ok, state} <-
             Kitsulan.Voice.E2E.apply_block(state, place, user_id, channel_id, block),
           do: {:ok, :ok, state, []}
    end

    with {:ok, :ok} <- run_place(guild_id, channel_id, command), do: :ok
  end

  @doc "Рассылка сверки эмодзи (`SendCallBroadcast`)."
  @spec send_call_broadcast(map(), non_neg_integer(), binary()) ::
          :ok | {:error, Kitsulan.Error.t()}
  def send_call_broadcast(%{guild_id: guild_id, channel_id: channel_id}, user_id, message) do
    place = place_module(guild_id)

    command = fn state ->
      with {:ok, state} <-
             Kitsulan.Voice.E2E.broadcast(state, place, user_id, channel_id, message),
           do: {:ok, :ok, state, []}
    end

    with {:ok, :ok} <- run_place(guild_id, channel_id, command), do: :ok
  end

  defp place_module(0), do: Kitsulan.Direct.Voice
  defp place_module(_guild_id), do: Kitsulan.Guilds.Voice

  defp run_place(0, channel_id, command), do: Kitsulan.Direct.Server.run(channel_id, command)
  defp run_place(guild_id, _channel_id, command), do: Server.run(guild_id, command)

  @doc "Событие вебхука LiveKit (уже проверенное) — процессу места."
  @spec webhook(map()) :: :ok
  def webhook(%{"event" => event} = body) do
    room = get_in(body, ["room", "name"])

    with {:ok, place, channel_id} <- parse_room(room) do
      case event do
        event
        when event in ["participant_joined", "participant_left", "participant_connection_aborted"] ->
          with {:ok, participant} <- participant(room, body["participant"] || %{}) do
            kind = if event == "participant_joined", do: :joined, else: :left
            deliver(place, room, participant, {kind, channel_id, participant})
          end

        "track_published" ->
          check_video(room, body["participant"] || %{}, body["track"] || %{})

        # `room_finished` и прочие события дорожек не нужны: уход каждого приходит
        # `participant_left`, флаги шлёт клиент, а потерянное находит сверка.
        _ ->
          :ok
      end
    end

    :ok
  end

  def webhook(_body), do: :ok

  # --- Потолки видео (Р323, Р339) ---

  # Видео сверх потолка инстанса — участника прочь из комнаты. Размеры кадра объявляет сам клиент:
  # это защита от клиента, не соблюдающего потолки (старого, чужого), а не от злоумышленника;
  # частоты кадров и битрейта в вебхуке нет.
  defp check_video(room, %{"identity" => identity}, track) do
    source = source(track)
    width = track["width"]
    height = track["height"]

    if source in [:camera, :screen_share] and is_integer(width) and is_integer(height) and
         not video_allowed?(source, width, height) do
      Logger.warning(
        "видео сверх потолка: #{source} #{width}x#{height}, потолок #{video_ceiling(source)}p — " <>
          "#{identity} убран из #{room}"
      )

      :telemetry.execute([:kitsulan, :voice, :video_over_ceiling], %{count: 1}, %{source: source})
      async(fn -> LiveKit.remove_participant(room, identity) end)
    end

    :ok
  end

  defp check_video(_room, _participant, _track), do: :ok

  @video_slack_percent 10

  @doc """
  Кадр `width`×`height` укладывается в потолок инстанса для камеры или показа экрана (Р323).
  Клиент Fluxer держит число точек кадра не больше, чем у 16:9 с высотой потолка
  (`ScreenShareOptions.resolveEffectiveScreenShareDimensions`, пресеты камеры), а пропорции —
  любые: узкое окно, повёрнутая камера. Поэтому сравнивается площадь, с запасом 10 % на округление;
  неизвестный размер (0) — не нарушение.
  """
  @spec video_allowed?(:camera | :screen_share, non_neg_integer(), non_neg_integer()) :: boolean()
  def video_allowed?(source, width, height) do
    ceiling = video_ceiling(source)
    width * height * 9 * 100 <= ceiling * ceiling * 16 * (100 + @video_slack_percent)
  end

  defp video_ceiling(:camera), do: Kitsulan.Instance.settings().max_camera_height
  defp video_ceiling(:screen_share), do: Kitsulan.Instance.settings().max_screen_share_height

  # Места уже нет — участника из его комнаты прочь.
  defp deliver(place, room, participant, event) do
    case event(place, event) do
      :ok -> :ok
      :not_found -> async(fn -> LiveKit.remove_participant(room, participant.identity) end)
    end
  end

  # --- Процесс ---

  @impl true
  def init(_) do
    if enabled?(), do: schedule(1_000)
    {:ok, %{claims: %{}, failures: 0, task: nil}}
  end

  @impl true
  def handle_call({:claim, user_id, place, connection_id, max}, _from, state) do
    previous = Map.get(state.claims, user_id)

    if previous == nil and max > 0 and map_size(state.claims) >= max do
      {:reply, {:error, :instance_full}, state}
    else
      claims = Map.put(state.claims, user_id, {place, connection_id})
      previous = if previous == {place, connection_id}, do: nil, else: previous
      {:reply, {:ok, previous}, %{state | claims: claims}}
    end
  end

  def handle_call({:claimed, user_id}, _from, state),
    do: {:reply, Map.get(state.claims, user_id), state}

  def handle_call(:participants, _from, state), do: {:reply, map_size(state.claims), state}

  @impl true
  def handle_cast({:release, user_id, connection_id}, state) do
    claims =
      case state.claims do
        %{^user_id => {_place, ^connection_id}} -> Map.delete(state.claims, user_id)
        claims -> claims
      end

    {:noreply, %{state | claims: claims}}
  end

  @impl true
  def handle_info(:reconcile, %{task: nil} = state) do
    task = Task.Supervisor.async_nolink(Kitsulan.Voice.Tasks, &fetch_rooms/0)
    {:noreply, %{state | task: task}}
  end

  def handle_info(:reconcile, state), do: {:noreply, state}

  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    schedule(interval())
    {:noreply, reconciled(%{state | task: nil}, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %Task{ref: ref}} = state) do
    schedule(interval())
    {:noreply, reconciled(%{state | task: nil}, {:error, reason})}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp schedule(after_ms), do: Process.send_after(self(), :reconcile, after_ms)

  defp interval, do: config(:reconcile_interval_ms) || 30_000

  # Комнаты этого инстанса и их участники: место → канал → участники.
  defp fetch_rooms do
    with {:ok, rooms} <- LiveKit.list_rooms() do
      Enum.reduce_while(rooms, {:ok, %{}}, fn room, {:ok, acc} ->
        with {:ok, place, channel_id} <- parse_room(room["name"]),
             {:ok, participants} <- LiveKit.list_participants(room["name"]) do
          parsed = for p <- participants, {:ok, p} <- [participant(room["name"], p)], do: p
          {:cont, {:ok, put_in(acc, [Access.key(place, %{}), channel_id], parsed)}}
        else
          :error -> {:cont, {:ok, acc}}
          error -> {:halt, error}
        end
      end)
    end
  end

  defp reconciled(state, {:ok, rooms}) do
    places = MapSet.new(Map.keys(rooms) ++ for({_user, {place, _}} <- state.claims, do: place))

    for place <- places do
      channels = Map.get(rooms, place, %{})

      if event(place, {:reconcile, channels}) == :not_found do
        for {channel_id, participants} <- channels, p <- participants do
          room = room(place, channel_id)
          async(fn -> LiveKit.remove_participant(room, p.identity) end)
        end
      end
    end

    %{state | failures: 0}
  end

  defp reconciled(state, error) do
    failures = state.failures + 1
    Logger.warning("голос: сверка с LiveKit не удалась (#{failures}) — #{inspect(error)}")

    if failures >= @max_failures and state.claims != %{} do
      # Не знаем, кто в голосе: состояние — прочь из интерфейса. Звонки в LiveKit не трогаем —
      # станет доступен, и сверка вернёт их.
      for place <- state.claims |> Map.values() |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
          do: event(place, :lost)

      %{state | failures: failures, claims: %{}}
    else
      %{state | failures: failures}
    end
  end
end
