defmodule Kitsulan.Voice do
  @moduledoc """
  Голос инстанса (Ш7, `docs/REVIEW_voice.md`). Голосовое состояние живёт в процессах мест
  (Р258, `Kitsulan.Voice.Place`): голосовой канал — в процессе сообщества, звонок в личном канале
  (Р283) — в процессе этого канала. Здесь — то, что выше одного места:

  - **Учёт подключений** (Р369, вместо одного подключения на человека — Р257): у человека их может
    быть несколько, с разных устройств и в разных местах; где какие — `claim/3`, `claims/1`. Новое
    подключение прежних не выбивает. Здесь же — предел подключений к голосу на инстанс (Р261).
  - **Узлы** (Р341, `Kitsulan.Voice.Nodes`): звонок живёт на одном узле LiveKit, узел выбирает
    процесс места. Здесь — проверка здоровья узлов раз в 10 с: три неудачи подряд — узел упал, его
    звонки переезжают на другой (`{:node_down, узел}` местам).
  - **Сверка с LiveKit** раз в 30 с поверх вебхуков (Р128) — с каждым узлом: комнаты и участники —
    процессам мест, они сравнивают со своим состоянием; несверенные узлы — в списке неизвестных, их
    подключения не трогаются. Три неудачи подряд — подключения этого узла уходят из интерфейса
    (`{:lost, узел}`); сами звонки в LiveKit при этом не трогаются: звонок живёт дольше ядра.
  - **Вебхуки** LiveKit — процессу места по имени комнаты, с узлом, чьим ключом подписаны; видео
    сверх потолков инстанса (Р323) — участника прочь из комнаты (Р339).
  - **Кластер ядра** (Р342): учёт подключений человека — у узла-владельца человека
    (`Kitsulan.Cluster.owner/1`), предел инстанса — по всем узлам; сверка и проверка узлов LiveKit — у
    лидера, здоровье узлов он рассылает всем (тема `voice`); «узел упал» и «узел потерян» — всем
    узлам, каждый передаёт местам своих людей (события идемпотентны). Состав сменился (Р343) — учёт
    людей, у которых теперь другой владелец, уходит к нему, места заново заявляют свои подключения
    (`reassert/3`: учёт упавшего узла не теряется), а лидер сверяет голос сразу.
  - **Имена:** комната — `kl-<ключ инстанса>-<сообщество>-<канал>` (Р128; личный канал —
    сообщество 0), участник — `user_<человек>_<соединение>`: этот вид разбирает клиент Fluxer.
    В атрибутах участника — подпись ядра (`kitsulan_proof`): по ней после перезапуска ядро узнаёт
    свои подключения.
  """

  use GenServer

  require Logger

  alias Kitsulan.Guilds.Server
  alias Kitsulan.Voice.{Keys, LiveKit, Nodes}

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
          | :connection_limit

  @proof "kitsulan_proof"
  @topic "voice"
  @max_failures 3
  @probe_ms 10_000
  # Досрочная сверка после смены состава кластера (Р343).
  @soon_ms 2_000
  @probe_timeout_ms 4_000
  @default_bitrate 64_000
  @min_bitrate 8_000

  def start_link(_), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  # --- Настройки ---

  @doc "Голос включён: хотя бы один узел LiveKit включён (Р341)."
  defdelegate enabled?, to: Nodes, as: :any?

  @doc "Верхний предел битрейта голосового канала, бит/с — настройка инстанса (Р261, Р323)."
  @spec max_bitrate() :: pos_integer()
  def max_bitrate, do: Kitsulan.Instance.settings().max_voice_bitrate

  @doc "Сколько подключений к голосу на сервере (Р261, Р323, Р369); 0 — без предела."
  @spec max_participants() :: non_neg_integer()
  def max_participants, do: Kitsulan.Instance.settings().max_voice_participants

  @doc "Нижний предел битрейта, бит/с."
  def min_bitrate, do: @min_bitrate

  @doc "Битрейт канала: свой или по умолчанию инстанса, не выше предела."
  @spec bitrate(Kitsulan.Guilds.Channel.t()) :: pos_integer()
  def bitrate(%{kind: kind, bitrate: 0}) when kind in [:stage, :broadcast],
    do: min(64_000, max_bitrate())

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
    :crypto.mac(:hmac, :sha256, proof_secret(), "voice|" <> room <> "|" <> identity)
    |> binary_part(0, 16)
    |> Base.url_encode64(padding: false)
  end

  # Ключ подписи — секрет встроенного LiveKit, как до узлов (Р341): подписи идущих звонков
  # переживают обновление ядра. Без встроенного узла — ключ из ключа инстанса.
  defp proof_secret do
    if Keys.loaded?() do
      {_key, secret} = Keys.get()
      secret
    else
      :crypto.hash(:sha256, Kitsulan.Instance.Key.sign("kitsulan voice proof"))
    end
  end

  @doc """
  Участник LiveKit (из вебхука или `ListParticipants`) в виде ядра: человек, соединение, наша ли
  подпись, что он сейчас публикует и на каком узле (`node`, Р341). Не наш вид имени — `:error`.
  """
  @spec participant(String.t(), map(), non_neg_integer()) :: {:ok, map()} | :error
  def participant(room, %{"identity" => identity} = participant, node_id) do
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
         stream: Enum.any?(tracks, &(source(&1) == :screen_share)),
         node: node_id
       }}
    end
  end

  def participant(_room, _participant, _node_id), do: :error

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

  # --- Учёт подключений (Р369) ---

  @doc """
  Человек входит в голос в месте `place` соединением `connection_id`: подключение учтено. Прежние
  его подключения остаются (Р369). На инстансе уже предел подключений — `{:error, :instance_full}`.
  Ответ `{:ok, nil}`: так же отвечал учёт до Р369 (с прежним подключением на месте `nil`), — узлы
  кластера разных версий понимают друг друга (Р354); прежнее подключение от узла старой версии
  новый вызывающий не выбивает.
  """
  @spec claim(non_neg_integer(), place(), non_neg_integer()) ::
          {:ok, {place(), non_neg_integer()} | nil} | {:error, :instance_full}
  def claim(user_id, place, connection_id),
    # Предел берёт вызывающий (процесс места): процесс учёта не ходит в базу.
    do: call_owner(user_id, {:claim, user_id, place, connection_id, max_participants()})

  @doc "Сколько подключений к голосу учитывает этот узел (метрики, Р339; в кластере — сумма по узлам)."
  @spec participants() :: non_neg_integer()
  def participants, do: GenServer.call(__MODULE__, :participants)

  @doc "Подключения человека: `[{место, соединение}]`."
  @spec claims(non_neg_integer()) :: [{place(), non_neg_integer()}]
  def claims(user_id) do
    case owner_of(user_id) do
      owner when owner == node() ->
        local_claims(user_id)

      owner ->
        try do
          :erpc.call(owner, __MODULE__, :local_claims, [user_id], 5_000)
        catch
          # Владелец старой версии (Р354) знает только одно подключение.
          :error, {:exception, :undef, _} -> List.wrap(call_owner(user_id, {:claimed, user_id}))
          _, _ -> local_claims(user_id)
        end
    end
  end

  @doc false
  # Подключения человека в учёте этого узла (`claims/1` с другого узла кластера).
  def local_claims(user_id), do: GenServer.call(__MODULE__, {:claims, user_id})

  @doc "Подключение закончилось; другие подключения человека не трогаются."
  @spec release(non_neg_integer(), non_neg_integer()) :: :ok
  def release(user_id, connection_id),
    do: GenServer.cast({__MODULE__, owner_of(user_id)}, {:release, user_id, connection_id})

  # Учёт человека — у узла-владельца (Р342); не отвечает — здесь.
  defp owner_of(user_id), do: Kitsulan.Cluster.owner({:user, user_id})

  defp call_owner(user_id, message) do
    case owner_of(user_id) do
      owner when owner == node() ->
        GenServer.call(__MODULE__, message)

      owner ->
        try do
          GenServer.call({__MODULE__, owner}, message)
        catch
          :exit, _ -> GenServer.call(__MODULE__, message)
        end
    end
  end

  @doc """
  Подключение места уже идёт — заявить его владельцу учёта, если тот о нём не знает (Р343: после
  смены состава кластера). Предела не проверяет.
  """
  @spec reassert(non_neg_integer(), place(), non_neg_integer()) :: :ok
  def reassert(user_id, place, connection_id),
    do:
      GenServer.cast(
        {__MODULE__, owner_of(user_id)},
        {:adopt_claim, user_id, place, connection_id}
      )

  @doc false
  # Места, где у людей этого узла есть подключения: сверка лидера спрашивает все узлы.
  def claimed_places, do: GenServer.call(__MODULE__, :claimed_places)

  @doc "Сверить сейчас (тесты и первый проход после старта)."
  def reconcile_now, do: send(__MODULE__, :reconcile)

  @doc "Проверить здоровье узлов сейчас (тесты)."
  def probe_now, do: send(__MODULE__, :probe)

  @doc """
  Узла больше нет (удалён в панели, Р341) — его звонки переезжают на другие узлы, как с упавшего.
  """
  @spec node_down(non_neg_integer()) :: :ok
  def node_down(node_id), do: notify_all({:node_down, node_id})

  # Событие узлов LiveKit — всем узлам кластера: места своих людей знает каждый узел сам.
  defp notify_all(event), do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, @topic, {:notify, event})

  @doc "Голосовые узлы изменились в панели (Р341): узлы кластера перечитают их."
  @spec nodes_changed() :: :ok
  def nodes_changed,
    do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, @topic, {:nodes_changed, node()})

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
  Кадр показа экрана (Р420) — процессу места вместе с каналом и подключением.
  """
  @spec put_preview(map(), non_neg_integer(), map()) :: :ok | {:error, Kitsulan.Error.t()}
  def put_preview(%{guild_id: guild_id, channel_id: channel_id} = ref, user_id, frame) do
    command = {__MODULE__, :put_preview_command, [place_module(guild_id), user_id, ref, frame]}
    with {:ok, :ok} <- run_place(guild_id, channel_id, command), do: :ok
  end

  @doc "Превью показа экрана для `viewer` (Р420)."
  @spec preview(map(), non_neg_integer(), non_neg_integer()) ::
          {:ok, map()} | {:error, Kitsulan.Error.t()}
  def preview(%{guild_id: guild_id, channel_id: channel_id} = ref, viewer, viewer_id) do
    command = {__MODULE__, :preview_command, [place_module(guild_id), viewer, ref, viewer_id]}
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
    command =
      {__MODULE__, :call_chain_command,
       [place_module(guild_id), viewer, channel_id, from_height, from_broadcast]}

    run_place(guild_id, channel_id, command)
  end

  @doc """
  Блок журнала от того, кто уже в звонке (`ApplyCallBlock`): с его голосового подключения
  `connection_id` (Р368; 0 — клиент до Р368).
  """
  @spec apply_call_block(map(), non_neg_integer(), non_neg_integer(), binary()) ::
          :ok | {:error, Kitsulan.Error.t()}
  def apply_call_block(
        %{guild_id: guild_id, channel_id: channel_id},
        user_id,
        connection_id,
        block
      ) do
    command =
      {__MODULE__, :apply_block_command,
       [place_module(guild_id), user_id, connection_id, channel_id, block]}

    with {:ok, :ok} <- run_place(guild_id, channel_id, command), do: :ok
  end

  @doc "Рассылка сверки эмодзи (`SendCallBroadcast`); подключение — как у `apply_call_block/4`."
  @spec send_call_broadcast(map(), non_neg_integer(), non_neg_integer(), binary()) ::
          :ok | {:error, Kitsulan.Error.t()}
  def send_call_broadcast(
        %{guild_id: guild_id, channel_id: channel_id},
        user_id,
        connection_id,
        message
      ) do
    command =
      {__MODULE__, :broadcast_command,
       [place_module(guild_id), user_id, connection_id, channel_id, message]}

    with {:ok, :ok} <- run_place(guild_id, channel_id, command), do: :ok
  end

  # --- Команды процесса места (`Kitsulan.Command`, Р343) ---

  @doc false
  def put_preview_command(state, place, user_id, ref, frame) do
    with {:ok, state} <-
           Kitsulan.Voice.Connections.put_preview(state, place, user_id, ref, frame),
         do: {:ok, :ok, state, []}
  end

  @doc false
  def preview_command(state, place, viewer, ref, viewer_id) do
    with {:ok, preview} <-
           Kitsulan.Voice.Connections.preview(state, place, viewer, ref, viewer_id),
         do: {:ok, preview, state, []}
  end

  @doc false
  def call_chain_command(state, place, viewer, channel_id, from_height, from_broadcast) do
    with {:ok, view} <-
           Kitsulan.Voice.E2E.view(state, place, viewer, channel_id, from_height, from_broadcast),
         do: {:ok, view, state, []}
  end

  @doc false
  def apply_block_command(state, place, user_id, connection_id, channel_id, block) do
    with {:ok, state} <-
           Kitsulan.Voice.E2E.apply_block(state, place, user_id, connection_id, channel_id, block),
         do: {:ok, :ok, state, []}
  end

  # Команда копии до Р368 — пока кластер обновляется по одной копии (Р354).
  @doc false
  def apply_block_command(state, place, user_id, channel_id, block),
    do: apply_block_command(state, place, user_id, 0, channel_id, block)

  @doc false
  def broadcast_command(state, place, user_id, connection_id, channel_id, message) do
    with {:ok, state} <-
           Kitsulan.Voice.E2E.broadcast(state, place, user_id, connection_id, channel_id, message),
         do: {:ok, :ok, state, []}
  end

  # Команда копии до Р368 — пока кластер обновляется по одной копии (Р354).
  @doc false
  def broadcast_command(state, place, user_id, channel_id, message),
    do: broadcast_command(state, place, user_id, 0, channel_id, message)

  defp place_module(0), do: Kitsulan.Direct.Voice
  defp place_module(_guild_id), do: Kitsulan.Guilds.Voice

  defp run_place(0, channel_id, command), do: Kitsulan.Direct.Server.run(channel_id, command)
  defp run_place(guild_id, _channel_id, command), do: Server.run(guild_id, command)

  @doc "Событие вебхука LiveKit (уже проверенное, с узлом, чьим ключом подписано) — процессу места."
  @spec webhook(Nodes.voice_node(), map()) :: :ok
  def webhook(node, %{"event" => event} = body) do
    room = get_in(body, ["room", "name"])

    with {:ok, place, channel_id} <- parse_room(room) do
      case event do
        event
        when event in ["participant_joined", "participant_left", "participant_connection_aborted"] ->
          with {:ok, participant} <- participant(room, body["participant"] || %{}, node.id) do
            kind = if event == "participant_joined", do: :joined, else: :left
            deliver(place, node, room, participant, {kind, channel_id, participant})
          end

        "track_published" ->
          check_video(node, room, body["participant"] || %{}, body["track"] || %{})

        # `room_finished` и прочие события дорожек не нужны: уход каждого приходит
        # `participant_left`, флаги шлёт клиент, а потерянное находит сверка.
        _ ->
          :ok
      end
    end

    :ok
  end

  def webhook(_node, _body), do: :ok

  # --- Потолки видео (Р323, Р339) ---

  # Видео сверх потолка инстанса — участника прочь из комнаты. Размеры кадра объявляет сам клиент:
  # это защита от клиента, не соблюдающего потолки (старого, чужого), а не от злоумышленника;
  # частоты кадров и битрейта в вебхуке нет.
  defp check_video(node, room, %{"identity" => identity}, track) do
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
      async(fn -> LiveKit.remove_participant(node, room, identity) end)
    end

    :ok
  end

  defp check_video(_node, _room, _participant, _track), do: :ok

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
  defp deliver(place, node, room, participant, event) do
    case event(place, event) do
      :ok -> :ok
      :not_found -> async(fn -> LiveKit.remove_participant(node, room, participant.identity) end)
    end
  end

  # --- Процесс ---

  @impl true
  def init(_) do
    Nodes.init_health()
    Phoenix.PubSub.subscribe(Kitsulan.PubSub, @topic)
    Phoenix.PubSub.subscribe(Kitsulan.PubSub, Kitsulan.Cluster.topic())
    first = config(:first_check_ms) || 1_000
    Process.send_after(self(), :reconcile, first)
    Process.send_after(self(), :probe, first)

    # `tick` — очередная сверка по расписанию: досрочная (смена состава) отменяет прежнюю; `soon` —
    # досрочную просили, пока шла сверка.
    {:ok, %{claims: %{}, failures: %{}, task: nil, probe: nil, tick: nil, soon: false}}
  end

  @impl true
  def handle_call({:claim, user_id, place, connection_id, max}, _from, state) do
    own = Map.get(state.claims, user_id, %{})

    if not Map.has_key?(own, connection_id) and max > 0 and instance_participants(state) >= max do
      {:reply, {:error, :instance_full}, state}
    else
      own = Map.put(own, connection_id, place)
      {:reply, {:ok, nil}, %{state | claims: Map.put(state.claims, user_id, own)}}
    end
  end

  def handle_call({:claims, user_id}, _from, state),
    do: {:reply, state.claims |> Map.get(user_id, %{}) |> to_list(), state}

  # Узлы до Р369 (Р354) спрашивают одно подключение.
  def handle_call({:claimed, user_id}, _from, state),
    do: {:reply, state.claims |> Map.get(user_id, %{}) |> to_list() |> List.first(), state}

  def handle_call(:participants, _from, state), do: {:reply, connections(state), state}

  def handle_call(:claimed_places, _from, state), do: {:reply, places(state), state}

  @impl true
  def handle_cast({:adopt_claim, user_id, place, connection_id}, state) do
    own = state.claims |> Map.get(user_id, %{}) |> Map.put_new(connection_id, place)
    {:noreply, %{state | claims: Map.put(state.claims, user_id, own)}}
  end

  def handle_cast({:release, user_id, connection_id}, state) do
    own = state.claims |> Map.get(user_id, %{}) |> Map.delete(connection_id)

    claims =
      if map_size(own) == 0,
        do: Map.delete(state.claims, user_id),
        else: Map.put(state.claims, user_id, own)

    {:noreply, %{state | claims: claims}}
  end

  defp to_list(own), do: for({connection_id, place} <- own, do: {place, connection_id})

  defp connections(state), do: state.claims |> Map.values() |> Enum.map(&map_size/1) |> Enum.sum()

  defp places(state),
    do: for({_user, own} <- state.claims, {_id, place} <- own, uniq: true, do: place)

  # Подключения к голосу на всех узлах кластера — для предела инстанса (Р261, Р369); узел не
  # ответил — без него.
  defp instance_participants(state) do
    others =
      Kitsulan.Cluster.others()
      |> :erpc.multicall(__MODULE__, :participants, [], 2_000)
      |> Enum.flat_map(fn
        {:ok, count} -> [count]
        _ -> []
      end)

    connections(state) + Enum.sum(others)
  end

  # Сверка и проверка узлов — у лидера кластера ядра (Р342); остальные ждут своей очереди. Сверка по
  # расписанию — с отметкой `tick`: отменённая досрочной не идёт.
  @impl true
  def handle_info({:reconcile, tick}, %{tick: tick} = state), do: handle_info(:reconcile, state)
  def handle_info({:reconcile, _stale}, state), do: {:noreply, state}

  def handle_info(:reconcile, %{task: nil} = state) do
    if Kitsulan.Cluster.leader?() do
      task = Task.Supervisor.async_nolink(Kitsulan.Voice.Tasks, &fetch_rooms/0)
      {:noreply, %{state | task: task}}
    else
      {:noreply, schedule_reconcile(state, interval())}
    end
  end

  def handle_info(:reconcile, state), do: {:noreply, state}

  # Состав кластера сменился (Р343): учёт людей с другим владельцем — ему, местам — заявить свои
  # подключения заново (`Kitsulan.Cluster.Places.Handoff`), лидеру — сверить через пару секунд.
  def handle_info({:cluster_changed, _members}, state) do
    {moved, kept} =
      Enum.split_with(state.claims, fn {user_id, _} -> owner_of(user_id) != node() end)

    for {user_id, own} <- moved,
        {connection_id, place} <- own,
        do:
          GenServer.cast(
            {__MODULE__, owner_of(user_id)},
            {:adopt_claim, user_id, place, connection_id}
          )

    state = %{state | claims: Map.new(kept)}

    cond do
      not Kitsulan.Cluster.leader?() -> {:noreply, state}
      state.task != nil -> {:noreply, %{state | soon: true}}
      true -> {:noreply, schedule_reconcile(state, @soon_ms)}
    end
  end

  def handle_info(:probe, %{probe: nil} = state) do
    if Kitsulan.Cluster.leader?() do
      task = Task.Supervisor.async_nolink(Kitsulan.Voice.Tasks, &probe_nodes/0)
      {:noreply, %{state | probe: task}}
    else
      schedule(:probe, probe_interval())
      {:noreply, state}
    end
  end

  def handle_info(:probe, state), do: {:noreply, state}

  # От лидера и панели (тема `voice`): события узлов LiveKit — местам своих людей, здоровье узлов —
  # в таблицу этого узла, правка узлов — перечитать.
  def handle_info({:notify, event}, state) do
    notify(state, event)
    {:noreply, state}
  end

  def handle_info({:health, node_id, health}, state) do
    Nodes.put_health(node_id, health)
    {:noreply, state}
  end

  # Свой узел уже перечитал сам.
  def handle_info({:nodes_changed, origin}, state) do
    if origin != node(), do: Nodes.forget()
    {:noreply, state}
  end

  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    state = schedule_reconcile(%{state | task: nil}, next_reconcile(state))
    {:noreply, reconciled(state, result)}
  end

  def handle_info({ref, result}, %{probe: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    schedule(:probe, probe_interval())
    {:noreply, probed(%{state | probe: nil}, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %Task{ref: ref}} = state) do
    Logger.warning("голос: сверка упала — #{inspect(reason)}")
    {:noreply, schedule_reconcile(%{state | task: nil}, next_reconcile(state))}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{probe: %Task{ref: ref}} = state) do
    Logger.warning("голос: проверка узлов упала — #{inspect(reason)}")
    schedule(:probe, probe_interval())
    {:noreply, %{state | probe: nil}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp schedule(message, after_ms), do: Process.send_after(self(), message, after_ms)

  defp schedule_reconcile(state, after_ms) do
    tick = make_ref()
    schedule({:reconcile, tick}, after_ms)
    %{state | tick: tick, soon: false}
  end

  defp next_reconcile(%{soon: true}), do: @soon_ms
  defp next_reconcile(_state), do: interval()

  defp interval, do: config(:reconcile_interval_ms) || 30_000
  defp probe_interval, do: config(:probe_interval_ms) || @probe_ms

  # Местам, где кто-то в голосе.
  # Места с подключениями людей всех узлов кластера ядра: своих — из учёта, чужих — спросить (Р342).
  defp claimed_everywhere(state) do
    others =
      Kitsulan.Cluster.others()
      |> :erpc.multicall(__MODULE__, :claimed_places, [], 5_000)
      |> Enum.flat_map(fn
        {:ok, places} -> places
        _ -> []
      end)

    places(state) ++ others
  end

  defp notify(state, event) do
    for place <- places(state), do: event(place, event)

    :ok
  end

  # --- Здоровье узлов (Р341) ---

  # Все узлы, и выключенные: на них могут доживать звонки.
  defp probe_nodes do
    nodes = Nodes.all()

    nodes
    |> Task.async_stream(&{&1.id, LiveKit.alive?(&1, @probe_timeout_ms)},
      timeout: @probe_timeout_ms + 1_000,
      on_timeout: :kill_task
    )
    |> Enum.zip(nodes)
    |> Enum.map(fn
      {{:ok, result}, _node} -> result
      {{:exit, _reason}, node} -> {node.id, false}
    end)
  end

  defp probed(state, results) do
    for {node_id, alive?} <- results do
      health = Nodes.health(node_id) || %{up: true, failures: 0}
      failures = if alive?, do: 0, else: health.failures + 1
      up = alive? or (health.up and failures < @max_failures)
      share_health(node_id, %{up: up, failures: failures})

      cond do
        health.up and not up ->
          Logger.warning("голос: узел #{node_name(node_id)} не отвечает — звонки переезжают")
          notify_all({:node_down, node_id})

        up and not health.up ->
          Logger.info("голос: узел #{node_name(node_id)} снова отвечает")

        true ->
          :ok
      end
    end

    state
  end

  # Здоровье узла — сюда и всем узлам кластера ядра (Р342): узел звонка выбирает любой из них.
  defp share_health(node_id, health) do
    Nodes.put_health(node_id, health)
    Phoenix.PubSub.broadcast_from(Kitsulan.PubSub, self(), @topic, {:health, node_id, health})
  end

  defp node_name(node_id) do
    case Nodes.get(node_id) do
      nil -> to_string(node_id)
      node -> node.name
    end
  end

  # --- Сверка ---

  # Комнаты этого инстанса и их участники на каждом узле: узел → `{:ok, место → канал →
  # участники}` или ошибка.
  defp fetch_rooms do
    nodes = Nodes.all()

    nodes
    |> Task.async_stream(&{&1.id, fetch_node(&1)}, timeout: 30_000, on_timeout: :kill_task)
    |> Enum.zip(nodes)
    |> Map.new(fn
      {{:ok, result}, _node} -> result
      {{:exit, reason}, node} -> {node.id, {:error, reason}}
    end)
  end

  defp fetch_node(node) do
    with {:ok, rooms} <- LiveKit.list_rooms(node) do
      Enum.reduce_while(rooms, {:ok, %{}}, fn room, {:ok, acc} ->
        with {:ok, place, channel_id} <- parse_room(room["name"]),
             {:ok, participants} <- LiveKit.list_participants(node, room["name"]) do
          parsed =
            for p <- participants, {:ok, p} <- [participant(room["name"], p, node.id)], do: p

          {:cont, {:ok, put_in(acc, [Access.key(place, %{}), channel_id], parsed)}}
        else
          :error -> {:cont, {:ok, acc}}
          error -> {:halt, error}
        end
      end)
    end
  end

  defp reconciled(state, results) do
    {known, unknown} =
      Enum.split_with(results, fn {_node, result} -> match?({:ok, _}, result) end)

    unknown = MapSet.new(unknown, &elem(&1, 0))

    # Место → канал → участники со всех сверенных узлов.
    rooms =
      Enum.reduce(known, %{}, fn {_node, {:ok, places}}, acc ->
        Enum.reduce(places, acc, fn {place, channels}, acc ->
          Enum.reduce(channels, acc, fn {channel_id, participants}, acc ->
            update_in(
              acc,
              [Access.key(place, %{}), Access.key(channel_id, [])],
              &(&1 ++ participants)
            )
          end)
        end)
      end)

    for {node_id, {:ok, places}} <- known do
      channels = places |> Map.values() |> Enum.flat_map(&Map.values/1)

      share_health(node_id, %{
        rooms: length(channels),
        participants: channels |> Enum.map(&length/1) |> Enum.sum()
      })
    end

    places = MapSet.new(Map.keys(rooms) ++ claimed_everywhere(state))

    for place <- places do
      channels = Map.get(rooms, place, %{})

      if event(place, {:reconcile, channels, unknown}) == :not_found do
        for {channel_id, participants} <- channels, p <- participants do
          room = room(place, channel_id)
          node = Nodes.get(p.node)
          async(fn -> LiveKit.remove_participant(node, room, p.identity) end)
        end
      end
    end

    failures =
      Map.new(results, fn {node_id, result} ->
        case result do
          {:ok, _} ->
            {node_id, 0}

          error ->
            count = Map.get(state.failures, node_id, 0) + 1

            # Выключенный в панели узел мог и вовсе уйти — не повод шуметь в журнале.
            level = if match?(%{enabled: false}, Nodes.get(node_id)), do: :debug, else: :warning

            Logger.log(
              level,
              "голос: сверка с узлом #{node_name(node_id)} не удалась (#{count}) — #{inspect(error)}"
            )

            # Не знаем, кто на узле: его подключения — прочь из интерфейса. Звонки в LiveKit не
            # трогаем — узел станет доступен, и сверка вернёт их.
            if count == @max_failures, do: notify_all({:lost, node_id})
            {node_id, count}
        end
      end)

    %{state | failures: failures}
  end
end
