defmodule Kitsulan.Voice.Connections do
  @moduledoc """
  Голосовые подключения места (Ш7, Р258; место — `Kitsulan.Voice.Place`): жизнь подключения
  одна для голосового канала сообщества и звонка в личном канале. Здесь — без базы, в процессе
  места; функции меняют его состояние (поле `voice`) и сами рассылают события через место; LiveKit
  вызывается в фоне (`Kitsulan.Voice.async/1`).

  **Подключение** проходит два шага:
  1. Вход (`update/5`): место разрешает (`Place.enter/3`), подключений человека в канале меньше
     предела (`Place.connection_limit/2`, Р369), предел инстанса (Р261) — `Kitsulan.Voice.claim/3`.
     Ответ — токен LiveKit; подключение «ждёт подтверждения» 30 с, его никому не видно.
  2. Вебхук `participant_joined` или сверка видят участника в комнате — подключение
     подтверждено, его видят все, кому место его показывает.

  **Подключений у человека может быть несколько** (Р369, вместо Р257): с разных устройств, в одном
  канале и в разных местах. Новое прежних не выбивает; флаги и выход — по номеру подключения, и с
  другого устройства того же человека.

  **Звонок живёт дольше ядра.** Обрыв шлюза сессии подключение не трогает. Ушёл из LiveKit сам
  (`participant_left`, обрыв сети) — подключение снято, но вернись он с тем же именем (LiveKit
  переподключает клиента сам) — его примут снова. После перезапуска ядра подключения
  восстанавливаются сверкой: участник с подписью ядра в атрибутах, которого место пускает, —
  наш. Закончило подключение ядро (выход, выбили, модератор отключил) — его имя 15 минут
  не принимается: так выгнанный не вернётся с продлённым LiveKit токеном.

  **Сверка** (раз в 30 с, `Kitsulan.Voice`): расхождение исправляется, только если оно видно два
  прохода подряд — снимок LiveKit мог отстать от вебхуков.

  Процесс места обрабатывает `{:voice_expire, id соединения}` вызовом `event/3` с
  `{:expire, id}`: так гаснет подключение, которое не дошло до LiveKit.

  **Зашифрованный звонок** (Ш7д, `Kitsulan.Voice.E2E`): вход — только с блоком журнала, который
  ядро проверило и записало до токена LiveKit; журналы каналов живут здесь же (`chains`). Участник
  журнала — подключение (Р369), поэтому вход в два шага: кадр без блока — место за подключением
  держится 30 с (`reserved`), клиенту — его номер; кадр с блоком для этого номера — токен.
  Подключение помнит, шифровался ли звонок при входе: флаг канала сменился — звонок кончается
  (Р326).

  **Узел звонка** (Р341, `Kitsulan.Voice.Nodes`): звонок в канале целиком на одном узле LiveKit
  (`calls`), пока в канале кто-то есть; подключение помнит свой узел (`node`). Первый вошедший в
  пустой канал — узел по закреплённому за каналом или по его задержкам. Узел упал или удалён — те,
  кто в звонке, получают новый токен и адрес другого узла (`{:node_down, узел}`). События и сверка
  чужого узла подключение не трогают: после переезда прежний узел ещё какое-то время его видит.
  """

  require Logger

  alias Kitsulan.Identity.User
  alias Kitsulan.{Repo, Snowflake}
  alias Kitsulan.Voice
  alias Kitsulan.Voice.{E2E, LiveKit, Nodes}

  @pending_ms 30_000
  # Сколько чужих показов экрана подключение может смотреть сразу (Ш7г).
  @max_watching 16
  @ended_ms 15 * 60_000
  @mismatch_passes 2

  @typedoc """
  * `by_id` — подключения: id соединения → подключение;
  * `ended` — закончившиеся по воле ядра, их имя LiveKit не принимается (id → до какого момента);
  * `strays` — участники комнат, которых ядро не знает: {канал, соединение} → сколько проходов
    сверки подряд;
  * `previews` — последний кадр показа экрана подключения (Ш7г): id соединения → JPEG или пакет E2EE с отметкой времени;
    живёт, пока идёт показ;
  * `chains` — журналы зашифрованных звонков (Ш7д): id канала → журнал (`Kitsulan.Voice.E2E`);
  * `calls` — узлы идущих звонков (Р341): id канала → id узла; уходит, когда канал пустеет.
  """
  @type t :: %__MODULE__{
          stages: map(),
          by_id: map(),
          ended: map(),
          strays: map(),
          previews: map(),
          chains: %{non_neg_integer() => E2E.chain()},
          calls: %{non_neg_integer() => non_neg_integer()}
        }
  defstruct stages: %{},
            by_id: %{},
            ended: %{},
            strays: %{},
            previews: %{},
            chains: %{},
            calls: %{}

  # Превью показа экрана (Ш7г): JPEG, не больше 256 КиБ.
  @max_preview_bytes 256 * 1024

  @typedoc "Кадр `UpdateVoiceState` в виде ядра."
  @type frame :: %{
          # Блок журнала зашифрованного звонка (Ш7д) — только при входе.
          optional(:e2e_block) => binary(),
          # Задержки клиента до узлов (Р341) — только при входе.
          optional(:node_latencies) => [Nodes.latency()],
          channel_id: non_neg_integer(),
          connection_id: non_neg_integer(),
          self_mute: boolean(),
          self_deaf: boolean(),
          self_video: boolean(),
          self_stream: boolean(),
          watching: [non_neg_integer()]
        }

  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "Никого в голосе: процессу места не нужно жить ради звонка."
  @spec empty?(t()) :: boolean()
  def empty?(%__MODULE__{by_id: by_id}), do: map_size(by_id) == 0

  @doc "Подключения места."
  @spec all(Kitsulan.Voice.Place.state()) :: [map()]
  def all(state), do: Map.values(state.voice.by_id)

  @doc "Подключения человека в этом месте (Р369: их может быть несколько)."
  @spec of_user(Kitsulan.Voice.Place.state(), non_neg_integer()) :: [map()]
  def of_user(state, user_id) do
    for {_id, %{user_id: ^user_id} = conn} <- state.voice.by_id, do: conn
  end

  @doc """
  Сколько людей в канале, кроме этого человека (предел канала): его другие подключения не в счёт,
  удержанные для входа (Р369) — в счёт.
  """
  @spec count_in(Kitsulan.Voice.Place.state(), non_neg_integer(), non_neg_integer()) ::
          non_neg_integer()
  def count_in(state, channel_id, except_user) do
    state.voice.by_id
    |> Map.values()
    |> Enum.filter(&(&1.channel_id == channel_id and &1.user_id != except_user))
    |> Enum.uniq_by(& &1.user_id)
    |> length()
  end

  # --- Превью показа экрана (Ш7г) ---

  @doc "Предел кадра превью, байты."
  @spec max_preview_bytes() :: pos_integer()
  def max_preview_bytes, do: @max_preview_bytes

  # Р420. Привязка к каналу обязательна: при переносе номер подключения сохраняется.
  @preview_ttl_ms 45_000

  def put_preview(state, place, user_id, %{connection_id: id, channel_id: channel}, frame) do
    with %{user_id: ^user_id, confirmed: true, self_stream: true, channel_id: ^channel} = conn <-
           state.voice.by_id[id] do
      encrypted = place.e2ee?(state, channel)
      size = byte_size(frame.image) + byte_size(frame.encrypted_image)

      cond do
        frame.clear and size == 0 ->
          {:ok, put_voice(state, %{state.voice | previews: Map.delete(state.voice.previews, id)})}

        frame.clear or size > @max_preview_bytes ->
          {:error,
           Kitsulan.Error.invalid("image", "превью: не больше 256 КиБ",
             reason: :too_long,
             params: %{max: @max_preview_bytes, unit: :bytes}
           )}

        encrypted and
            not (frame.image == "" and
                   match?(<<"KLP1", _::binary-size(32), _::binary>>, frame.encrypted_image) and
                   size > 160 and in_epoch?(state, conn, frame.epoch)) ->
          {:error, no_stream()}

        not encrypted and
            (frame.encrypted_image != "" or frame.epoch != 0 or
               not match?(<<0xFF, 0xD8, 0xFF, _::binary>>, frame.image)) ->
          {:error, Kitsulan.Error.invalid("image", "превью: нужен JPEG", reason: :bad_format)}

        true ->
          preview =
            Map.put(Map.delete(frame, :clear), :updated_at_ms, System.system_time(:millisecond))

          previews = Map.put(state.voice.previews, id, preview)
          {:ok, put_voice(state, %{state.voice | previews: previews})}
      end
    else
      _ -> {:error, no_stream()}
    end
  end

  def preview(state, place, viewer, %{connection_id: id, channel_id: channel}, viewer_id) do
    with %{channel_id: ^channel, confirmed: true, self_stream: true} = sender <-
           state.voice.by_id[id],
         %{updated_at_ms: at} = frame <- state.voice.previews[id],
         true <- (System.system_time(:millisecond) - at) in 0..@preview_ttl_ms,
         true <- place.visible?(state, viewer, channel),
         true <- place.admits?(state, viewer, channel) do
      if place.e2ee?(state, channel) do
        with %{user_id: ^viewer, channel_id: ^channel, confirmed: true} = receiver <-
               state.voice.by_id[viewer_id],
             true <-
               frame.encrypted_image != "" and in_epoch?(state, sender, frame.epoch) and
                 in_epoch?(state, receiver, frame.epoch) do
          {:ok, frame}
        else
          _ -> {:error, no_stream()}
        end
      else
        if frame.image != "", do: {:ok, frame}, else: {:error, no_stream()}
      end
    else
      _ -> {:error, no_stream()}
    end
  end

  defp in_epoch?(state, conn, epoch) do
    chain = state.voice.chains[conn.channel_id]

    chain != nil and conn[:e2e_id] == conn.connection_id and
      List.keymember?(chain.participants, conn.connection_id, 0) and
      elem(Kitsulan.Voice.E2E.Native.heights(chain.ref), 0) == epoch
  end

  defp no_stream, do: Kitsulan.Error.new(:not_found, "показ экрана не найден")

  # --- От сессии ---

  @doc """
  Кадр `UpdateVoiceState` от сессии человека: вход, смена канала, флаги или выход. Ответ —
  `{:server, сведения}` (подключиться к LiveKit), `{:reserved, сведения}` (вход в зашифрованный
  звонок: прислать блок журнала для этого подключения, Р369), `:updated` или отказ.
  """
  @spec update(Kitsulan.Voice.Place.state(), module(), pid(), non_neg_integer(), frame()) ::
          {{:ok, :updated | {:server, map()} | {:reserved, map()}} | {:error, Voice.reject()},
           Kitsulan.Voice.Place.state()}
  def update(state, place, session, user_id, frame) do
    {reply, state} = do_update(state, place, session, user_id, frame)
    {reply, E2E.sync(state, place)}
  end

  defp do_update(state, place, session, user_id, frame) do
    existing = own(state, user_id, frame.connection_id)

    cond do
      frame.channel_id == 0 ->
        {{:ok, :updated}, leave(state, place, session, user_id, frame.connection_id)}

      # Вход в зашифрованный звонок, второй шаг (Р369): блок журнала для удержанного подключения.
      match?(%{reserved: true, channel_id: ch} when ch == frame.channel_id, existing) ->
        complete(state, place, session, existing, frame)

      # Удержанное — для другого канала: клиент передумал, вход заново.
      match?(%{reserved: true}, existing) ->
        state = drop(state, place, existing.connection_id, :ended)
        enter(state, place, session, user_id, %{frame | connection_id: 0}, nil)

      match?(%{channel_id: ch} when ch == frame.channel_id, existing) ->
        {{:ok, :updated}, flags(state, place, existing, frame)}

      true ->
        enter(state, place, session, user_id, frame, existing)
    end
  end

  # Подключение человека с этим номером в этом месте — и с другого его устройства (Р369).
  defp own(_state, _user_id, 0), do: nil

  defp own(state, user_id, connection_id) do
    case state.voice.by_id[connection_id] do
      %{user_id: ^user_id} = conn -> conn
      _ -> nil
    end
  end

  @doc """
  Выйти из голоса: подключение человека с этим номером — и с другого его устройства (Р369); номер
  0 — подключения сессии `session`.
  """
  @spec leave(
          Kitsulan.Voice.Place.state(),
          module(),
          pid() | nil,
          non_neg_integer(),
          non_neg_integer()
        ) ::
          Kitsulan.Voice.Place.state()
  def leave(state, place, session, user_id, connection_id) do
    targets =
      if connection_id == 0,
        do: for(conn <- of_user(state, user_id), conn.session == session, do: conn),
        else: List.wrap(own(state, user_id, connection_id))

    targets
    |> Enum.reduce(state, &drop(&2, place, &1.connection_id, :ended))
    |> E2E.sync(place)
  end

  @doc "Отключить подключение по воле ядра или модератора."
  @spec disconnect(Kitsulan.Voice.Place.state(), module(), non_neg_integer()) ::
          Kitsulan.Voice.Place.state()
  def disconnect(state, place, connection_id),
    do: state |> drop(place, connection_id, :ended) |> E2E.sync(place)

  @doc """
  Перенести подключение в другой канал места (модератор): новый токен — его сессиям. Для звонка в
  том канале нет годного узла — подключение остаётся, где было.
  """
  @spec move(Kitsulan.Voice.Place.state(), module(), map(), non_neg_integer()) ::
          Kitsulan.Voice.Place.state()
  def move(state, place, conn, channel_id) do
    case call_node(state, place, channel_id, []) do
      {:ok, node, state} ->
        {info, state} = relocate(state, place, conn, channel_id, node)
        send_server(state, place, conn, info)
        E2E.sync(state, place)

      {:error, :unavailable} ->
        Logger.warning("голос: перенос в канал #{channel_id} — нет годного узла")
        state
    end
  end

  # Флаги подключения. Сессия подключения — та, что вошла: кадр мог прийти и с другого устройства
  # того же человека (Р369).
  defp flags(state, place, conn, frame) do
    updated = Map.merge(conn, self_flags(state, conn, frame)) |> drop_lost_flags(conn.grant)
    state = put(state, updated)

    if conn.confirmed and self_flags(conn) != self_flags(updated),
      do: broadcast(state, place, updated),
      else: state
  end

  defp self_flags(source),
    do: Map.take(source, [:self_mute, :self_deaf, :self_video, :self_stream, :watching])

  # Флаги из кадра; чьи показы смотрит — только подключения того же канала, кроме своего, без
  # повторов и не больше @max_watching (Ш7г).
  defp self_flags(state, conn, frame) do
    channel_id = Map.get(conn, :channel_id, frame.channel_id)
    own = Map.get(conn, :connection_id)

    watching =
      frame
      |> Map.get(:watching, [])
      |> Enum.uniq()
      |> Enum.filter(fn id ->
        id != own and match?(%{channel_id: ^channel_id}, state.voice.by_id[id])
      end)
      |> Enum.take(@max_watching)

    frame
    |> Map.take([:self_mute, :self_deaf, :self_video, :self_stream])
    |> Map.put(:watching, watching)
  end

  # Вход: новое подключение или своё — в другой канал (`existing`).
  defp enter(state, place, session, user_id, frame, existing) do
    with :ok <- if(Voice.enabled?(), do: :ok, else: {:error, :unavailable}),
         :ok <- place.enter(state, user_id, frame.channel_id),
         :ok <- connection_room(state, place, user_id, frame.channel_id),
         # Зашифрованный звонок (Ш7д): блок входа проверен до всего остального, записан — когда
         # подключение принято; новое подключение без блока — место удержано (Р369).
         {:ok, entry} <-
           E2E.check_entry(
             state,
             place,
             user_id,
             existing && existing.connection_id,
             frame.channel_id,
             Map.get(frame, :e2e_block, "")
           ) do
      if entry == :reserve,
        do: reserve(state, place, session, user_id, frame),
        else: accept(state, place, session, user_id, frame, existing, entry)
    else
      {:error, reason} -> {{:error, reason}, state}
    end
  end

  defp accept(state, place, session, user_id, frame, existing, pending) do
    case call_node(state, place, frame.channel_id, Map.get(frame, :node_latencies, [])) do
      {:ok, node, state} ->
        case existing do
          # Своё подключение — в другой канал: то же соединение, новая комната.
          %{} = conn ->
            # В другом канале прежние показы не видны — список начинается заново.
            conn = Map.merge(conn, self_flags(state, %{}, Map.put(frame, :watching, [])))
            {info, state} = relocate(state, place, conn, frame.channel_id, node)
            {{:ok, {:server, info}}, commit(state, place, pending, conn)}

          nil ->
            join(state, place, session, user_id, frame, pending, node)
        end

      {:error, reason} ->
        {{:error, reason}, state}
    end
  end

  # Подключений человека в канале — меньше предела канала (Р369).
  defp connection_room(state, place, user_id, channel_id) do
    inside = Enum.count(of_user(state, user_id), &(&1.channel_id == channel_id))

    if inside < place.connection_limit(state, channel_id),
      do: :ok,
      else: {:error, :connection_limit}
  end

  defp join(state, place, session, user_id, frame, pending, node) do
    connection_id = Snowflake.next_id()

    case Voice.claim(user_id, place.place(state), connection_id) do
      {:error, reason} ->
        {{:error, reason}, state}

      {:ok, _} ->
        conn = new_conn(state, connection_id, user_id, session, frame)
        {info, conn} = server_info(state, place, conn, node)

        {{:ok, {:server, info}},
         state |> put(conn) |> expire_later(connection_id) |> commit(place, pending, conn)}
    end
  end

  # Вход в зашифрованный звонок, первый шаг (Р369): клиенту — номер подключения, место держится
  # 30 с; учтено оно сразу — и для пределов, и для инстанса.
  defp reserve(state, place, session, user_id, frame) do
    connection_id = Snowflake.next_id()

    case Voice.claim(user_id, place.place(state), connection_id) do
      {:error, reason} ->
        {{:error, reason}, state}

      {:ok, _} ->
        # Удерживается только вход в зашифрованный канал: пересчёт после команд места (`recheck/2`)
        # сверяет флаг шифрования подключения с каналом и иначе снял бы удержание до второго шага.
        conn =
          state
          |> new_conn(connection_id, user_id, session, frame)
          |> Map.merge(%{reserved: true, e2ee: true})

        info = %{
          guild_id: Voice.guild_id(place.place(state)),
          channel_id: frame.channel_id,
          connection_id: connection_id
        }

        {{:ok, {:reserved, info}}, state |> put(conn) |> expire_later(connection_id)}
    end
  end

  # Вход в зашифрованный звонок, второй шаг (Р369): блок журнала для удержанного подключения —
  # токен. Журнал ушёл вперёд — место держится; другой отказ — освобождается.
  defp complete(state, place, session, conn, frame) do
    with :ok <- if(Voice.enabled?(), do: :ok, else: {:error, :unavailable}),
         :ok <- place.enter(state, conn.user_id, conn.channel_id),
         {:ok, pending} <-
           E2E.check_entry(
             state,
             place,
             conn.user_id,
             conn.connection_id,
             conn.channel_id,
             Map.get(frame, :e2e_block, "")
           ),
         {:ok, node, state} <-
           call_node(state, place, conn.channel_id, Map.get(frame, :node_latencies, [])) do
      conn =
        conn
        |> Map.delete(:reserved)
        |> Map.put(:session, session)
        |> Map.merge(self_flags(state, %{}, frame))

      {info, conn} = server_info(state, place, conn, node)

      {{:ok, {:server, info}},
       state |> put(conn) |> expire_later(conn.connection_id) |> commit(place, pending, conn)}
    else
      {:error, :e2e_stale} -> {{:error, :e2e_stale}, state}
      {:error, reason} -> {{:error, reason}, drop(state, place, conn.connection_id, :ended)}
    end
  end

  defp new_conn(state, connection_id, user_id, session, frame) do
    Map.merge(
      %{
        connection_id: connection_id,
        user_id: user_id,
        channel_id: frame.channel_id,
        session: session,
        confirmed: false,
        grant: nil,
        shown: nil,
        user: nil,
        missing: 0
      },
      self_flags(state, %{}, frame)
    )
  end

  # Не дошло до LiveKit за 30 с — снять (`{:expire, id}`). Срок — в подключении: второй шаг входа
  # (Р369) его продлевает, а прежний таймер тогда ничего не снимает.
  defp expire_later(state, connection_id) do
    deadline = System.monotonic_time(:millisecond) + @pending_ms
    Process.send_after(self(), {:voice_expire, connection_id}, @pending_ms)
    put(state, Map.put(state.voice.by_id[connection_id], :expires, deadline))
  end

  # Записать вход в журнал звонка (Ш7д). Другое подключение человека с тем же участником журнала —
  # прежний клиент, у которого участник — человек (Р369), — выбито, как до Р369.
  defp commit(state, _place, nil, _conn), do: state

  defp commit(state, place, pending, conn) do
    id = E2E.participant(pending)

    state =
      for(
        other <- of_user(state, conn.user_id),
        other.connection_id != conn.connection_id,
        other.channel_id == conn.channel_id,
        other[:e2e_id] == id,
        do: other.connection_id
      )
      |> Enum.reduce(state, &drop(&2, place, &1, :ended))

    E2E.commit(state, place, pending, conn.connection_id)
  end

  # Сменить комнату подключения: новый токен, старая комната — без него. Видно уже в новом канале.
  defp relocate(state, place, conn, channel_id, node) do
    old = conn.channel_id
    if old != channel_id, do: remove_from_livekit(state, place, conn)
    {info, moved} = server_info(state, place, %{conn | channel_id: channel_id, missing: 0}, node)

    moved =
      if old != channel_id and conn.confirmed,
        do: Map.put(moved, :entrance_pending, true),
        else: moved

    state = state |> put(moved) |> unpin_empty()

    state =
      if conn.confirmed and old != channel_id,
        do: broadcast_move(state, place, moved, old),
        else: state

    {info, state}
  end

  # --- Узел звонка (Р341) ---

  # Узел звонка в канале: звонок уже идёт — его узел, пока тот жив (выключенный администратором
  # узел звонок доживает); иначе — новый (`Kitsulan.Voice.Nodes.choose/4`), и те, кто уже в звонке,
  # переезжают на него. Годного узла нет — `:unavailable`.
  defp call_node(state, place, channel_id, latencies) do
    current = state.voice.calls[channel_id]
    node = current && Nodes.get(current)

    if node != nil and Nodes.up?(node.id) do
      {:ok, node, state}
    else
      e2ee = place.e2ee?(state, channel_id)
      pinned = place.voice_node(state, channel_id)

      case Nodes.choose(e2ee, pinned, latencies, List.wrap(current)) do
        nil ->
          {:error, :unavailable}

        chosen ->
          Logger.info(
            "голос: звонок #{Voice.room(place.place(state), channel_id)} — узел #{chosen.name}" <>
              if(current, do: " (переезд с #{current})", else: "")
          )

          calls = Map.put(state.voice.calls, channel_id, chosen.id)
          state = put_voice(state, %{state.voice | calls: calls})
          {:ok, chosen, if(current, do: move_call(state, place, channel_id, chosen), else: state)}
      end
    end
  end

  @doc "Р419. Сменить узел всего активного звонка, сохранив подключения и журнал шифрования."
  def change_region(state, place, channel_id, requested, latencies) do
    e2ee = place.e2ee?(state, channel_id)
    current = state.voice.calls[channel_id]

    case Nodes.choose(e2ee, requested, latencies) do
      nil ->
        {:error, :unavailable}

      node when requested != 0 and node.id != requested ->
        {:error, :unavailable}

      node when node.id == current ->
        {:ok, state}

      node ->
        calls = Map.put(state.voice.calls, channel_id, node.id)
        state = put_voice(state, %{state.voice | calls: calls})
        {:ok, move_call(state, place, channel_id, node)}
    end
  end

  # Звонок переезжает на другой узел: каждому в канале — новый токен и адрес. Прежний узел их не
  # выгоняет: клиент уходит с него сам, остатки убирает сверка.
  defp move_call(state, place, channel_id, node) do
    state.voice.by_id
    |> Map.values()
    |> Enum.filter(&(&1.channel_id == channel_id and &1[:node] != node.id))
    |> Enum.reduce(state, fn conn, state ->
      {info, moved} = server_info(state, place, %{conn | missing: 0}, node)
      state = put(state, moved)
      send_server(state, place, moved, info)
      state
    end)
  end

  # Каналы без подключений — без узла звонка.
  defp unpin_empty(state) do
    busy = MapSet.new(Map.values(state.voice.by_id), & &1.channel_id)
    calls = Map.filter(state.voice.calls, fn {channel_id, _node} -> channel_id in busy end)
    put_voice(state, %{state.voice | calls: calls})
  end

  defp broadcast_channel?(state, place, channel_id),
    do: place == Kitsulan.Guilds.Voice and Kitsulan.Guilds.Broadcast.channel?(state, channel_id)

  defp server_info(state, place, conn, node) do
    where = place.place(state)
    room = Voice.room(where, conn.channel_id)
    identity = Voice.identity(conn.user_id, conn.connection_id)
    grant = place.grant(state, conn.user_id, conn.channel_id, conn.connection_id)

    token =
      LiveKit.join_token(
        node,
        room,
        identity,
        to_string(conn.user_id),
        # Старый токен зрителя сам по себе не даёт подписку на эфир.
        if(broadcast_channel?(state, place, conn.channel_id),
          do: %{sources: [], subscribe: false, data: false},
          else: grant
        ),
        Voice.attributes(room, identity)
      )

    e2ee = place.e2ee?(state, conn.channel_id)

    info = %{
      guild_id: Voice.guild_id(where),
      channel_id: conn.channel_id,
      connection_id: conn.connection_id,
      token: token,
      endpoint: node.public_url,
      e2ee: e2ee
    }

    {info,
     conn
     |> Map.put(:grant, grant)
     |> Map.put(:e2ee, e2ee)
     |> Map.put(:node, node.id)
     |> drop_lost_flags(grant)}
  end

  # Новый токен (перенос, переезд звонка) — всем сессиям человека: подключений у него может быть
  # несколько (Р369), клиент берёт только своё — по номеру подключения.
  defp send_server(state, place, conn, info) do
    user_id = conn.user_id
    place.deliver(state, &if(&1 == user_id, do: {:voice_server, info}))
  end

  # --- От LiveKit и сверки ---

  @doc """
  Состав кластера ядра сменился (Р343): заявить свои подключения владельцам учёта людей заново —
  учёт мог уехать к другому узлу или пропасть с упавшим.
  """
  @spec reclaim(Kitsulan.Voice.Place.state(), module()) :: Kitsulan.Voice.Place.state()
  def reclaim(state, place) do
    where = place.place(state)
    for {id, conn} <- state.voice.by_id, do: Voice.reassert(conn.user_id, where, id)
    state
  end

  @doc "Событие LiveKit, сверки или другого места (`Kitsulan.Voice`)."
  @spec event(Kitsulan.Voice.Place.state(), module(), term()) :: Kitsulan.Voice.Place.state()
  def event(state, place, event), do: state |> do_event(place, event) |> E2E.sync(place)

  defp do_event(state, place, {:joined, channel_id, participant}) do
    case state.voice.by_id[participant.connection_id] do
      # С прежнего узла после переезда (Р341) — не в счёт.
      %{user_id: user_id, channel_id: ^channel_id} = conn when user_id == participant.user_id ->
        if conn[:node] == participant.node, do: confirm(state, place, conn), else: state

      _ ->
        adopt(state, place, channel_id, participant)
    end
  end

  defp do_event(state, place, {:left, channel_id, participant}) do
    case state.voice.by_id[participant.connection_id] do
      %{user_id: user_id, channel_id: ^channel_id} = conn
      when user_id == participant.user_id and conn.node == participant.node ->
        drop(state, place, participant.connection_id, :gone)

      _ ->
        state
    end
  end

  defp do_event(state, place, {:kick, user_id, connection_id}) do
    case state.voice.by_id[connection_id] do
      %{user_id: ^user_id} -> drop(state, place, connection_id, :ended)
      _ -> state
    end
  end

  # Не знаем, кто на узле: его подключения — прочь из интерфейса, звонков не трогая.
  defp do_event(state, place, {:lost, node_id}) do
    state = put_voice(state, %{state.voice | strays: %{}})

    for({id, conn} <- state.voice.by_id, conn[:node] == node_id, do: id)
    |> Enum.reduce(state, &drop(&2, place, &1, :gone))
  end

  # Узел упал или удалён (Р341): его звонки — на другие узлы.
  defp do_event(state, place, {:node_down, node_id}) do
    for({channel_id, ^node_id} <- state.voice.calls, do: channel_id)
    |> Enum.reduce(state, fn channel_id, state ->
      case call_node(state, place, channel_id, []) do
        {:ok, _node, state} ->
          state

        {:error, :unavailable} ->
          Logger.warning("голос: звонку в канале #{channel_id} некуда переехать")
          state
      end
    end)
  end

  defp do_event(state, place, {:reconcile, channels, unknown}),
    do: reconcile(state, place, channels, unknown)

  defp do_event(state, place, {:expire, connection_id}) do
    case state.voice.by_id[connection_id] do
      %{confirmed: false} = conn ->
        if System.monotonic_time(:millisecond) >= Map.get(conn, :expires, 0),
          do: drop(state, place, connection_id, :ended),
          else: state

      _ ->
        state
    end
  end

  defp confirm(state, place, %{confirmed: true} = conn) do
    # Вошёл снова с тем же именем — с токеном, который LiveKit продлил со старыми правами.
    conn = push_grant(state, place, conn, conn.grant)
    {pending, conn} = Map.pop(conn, :entrance_pending)
    state = put(state, %{conn | missing: 0})
    if pending, do: Voice.EntranceSounds.joined(state, place, conn), else: state
  end

  defp confirm(state, place, conn) do
    conn = %{conn | confirmed: true, missing: 0, user: Repo.get(User, conn.user_id)}

    if broadcast_channel?(state, place, conn.channel_id) do
      state = put(state, conn)
      grant = place.grant(state, conn.user_id, conn.channel_id, conn.connection_id)
      conn = push_grant(state, place, %{conn | grant: grant}, grant)
      broadcast(put(state, conn), place, conn)
    else
      broadcast(put(state, conn), place, conn) |> Voice.EntranceSounds.joined(place, conn)
    end
  end

  # Участник, которого ядро не ждало: после перезапуска ядра, после обрыва в LiveKit. Свой —
  # принять, чужой или закончившийся — прочь.
  defp adopt(state, place, channel_id, participant) do
    with false <- broadcast_channel?(state, place, channel_id),
         true <- participant.ours,
         false <- ended?(state, participant.connection_id),
         true <- place.admits?(state, participant.user_id, channel_id),
         {:ok, _} <-
           Voice.claim(participant.user_id, place.place(state), participant.connection_id) do
      conn = %{
        connection_id: participant.connection_id,
        user_id: participant.user_id,
        channel_id: channel_id,
        session: nil,
        confirmed: true,
        self_mute: participant.mic_muted,
        self_deaf: false,
        self_video: participant.video,
        self_stream: participant.stream,
        watching: [],
        grant: place.grant(state, participant.user_id, channel_id, participant.connection_id),
        # Журнала после перезапуска нет: клиенты начнут его заново (`ApplyCallBlock`).
        e2ee: place.e2ee?(state, channel_id),
        shown: nil,
        user: Repo.get(User, participant.user_id),
        missing: 0,
        node: participant.node
      }

      conn = push_grant(state, place, conn, conn.grant)
      broadcast(put(state, conn), place, conn)
    else
      _ ->
        room = Voice.room(place.place(state), channel_id)
        node = Nodes.get(participant.node)
        Voice.async(fn -> LiveKit.remove_participant(node, room, participant.identity) end)
        state
    end
  end

  # `unknown` — узлы, которые сверить не удалось: их подключения не трогаются.
  defp reconcile(state, place, channels, unknown) do
    seen =
      for {channel_id, participants} <- channels,
          p <- participants,
          into: %{},
          do: {{channel_id, p.connection_id, p.node}, {channel_id, p}}

    # Подтверждённые, которых нет в комнате своего узла, — снять на втором проходе подряд; ждущие,
    # которые уже в комнате, — подтвердить.
    state =
      Enum.reduce(Map.values(state.voice.by_id), state, fn conn, state ->
        present? = Map.has_key?(seen, {conn.channel_id, conn.connection_id, conn[:node]})

        cond do
          present? and (not conn.confirmed or conn[:entrance_pending] == true) ->
            confirm(state, place, conn)

          present? ->
            put(state, %{conn | missing: 0})

          conn[:node] in unknown ->
            state

          not conn.confirmed ->
            state

          conn.missing + 1 >= @mismatch_passes ->
            drop(state, place, conn.connection_id, :gone)

          true ->
            put(state, %{conn | missing: conn.missing + 1})
        end
      end)

    # Участники в комнатах, которых ядро не знает (или знает в другом канале либо на другом узле), —
    # на втором проходе подряд: принять своего, остальных прочь.
    {strays, state} =
      Enum.reduce(seen, {%{}, state}, fn {key, {channel_id, p}}, {strays, state} ->
        node = p.node

        known? =
          match?(%{channel_id: ^channel_id, node: ^node}, state.voice.by_id[p.connection_id])

        passes = Map.get(state.voice.strays, key, 0) + 1

        cond do
          known? -> {strays, state}
          passes >= @mismatch_passes -> {strays, stray(state, place, channel_id, p)}
          true -> {Map.put(strays, key, passes), state}
        end
      end)

    put_voice(state, %{state.voice | strays: strays})
  end

  # Своё подключение в чужой комнате (не дошёл переход, прежний узел после переезда) — прочь только
  # оттуда.
  defp stray(state, place, channel_id, participant) do
    if Map.has_key?(state.voice.by_id, participant.connection_id) do
      room = Voice.room(place.place(state), channel_id)
      node = Nodes.get(participant.node)
      Voice.async(fn -> LiveKit.remove_participant(node, room, participant.identity) end)
      state
    else
      adopt(state, place, channel_id, participant)
    end
  end

  # --- После команд места ---

  @doc """
  После команды места: права подключений пересчитать. Место больше не пускает — отключить;
  изменились права — `UpdateParticipant`; снято право на камеру или показ экрана — их флаги гаснут
  (Ш7г): LiveKit дорожку снимет сам, а значок не должен висеть до нового кадра клиента; изменилось
  видимое (заглушён модератором, нет права говорить, флаги) — разослать.
  """
  @spec recheck(Kitsulan.Voice.Place.state(), module()) :: Kitsulan.Voice.Place.state()
  def recheck(state, place) do
    Enum.reduce(Map.values(state.voice.by_id), state, fn conn, state ->
      # Флаг шифрования канала сменился (Ш7д, Р326) — звонок кончается.
      if place.admits?(state, conn.user_id, conn.channel_id) and
           Map.get(conn, :e2ee, false) == place.e2ee?(state, conn.channel_id) do
        grant = place.grant(state, conn.user_id, conn.channel_id, conn.connection_id)

        conn =
          if conn.confirmed and grant != conn.grant,
            do: push_grant(state, place, conn, grant),
            else: conn

        updated = %{conn | grant: grant} |> drop_lost_flags(grant)
        state = put(state, updated)

        if updated.confirmed and
             (shown(place.view(state, updated)) != updated.shown or
                self_flags(updated) != self_flags(conn)),
           do: broadcast(state, place, updated),
           else: state
      else
        drop(state, place, conn.connection_id, :ended)
      end
    end)
    |> E2E.sync(place)
  end

  # Камера и показ экрана без права на них — выключены.
  defp drop_lost_flags(conn, %{sources: sources}) do
    %{
      conn
      | self_video: conn.self_video and :camera in sources,
        self_stream: conn.self_stream and :screen_share in sources
    }
  end

  defp push_grant(state, place, conn, grant) do
    room = Voice.room(place.place(state), conn.channel_id)
    identity = Voice.identity(conn.user_id, conn.connection_id)
    node = Nodes.get(conn[:node])

    if place.view(state, conn)[:stage_id] != nil do
      # Выход на сцену и немедленный возврат в зал должны дойти до LiveKit в том же порядке.
      # Ждёт только фоновая задача этого подключения, не процесс сообщества.
      previous = conn[:grant_task]

      {:ok, task} =
        Task.Supervisor.start_child(Kitsulan.Voice.Tasks, fn ->
          if is_pid(previous) do
            ref = Process.monitor(previous)

            receive do
              {:DOWN, ^ref, :process, ^previous, _} -> :ok
            end
          end

          case LiveKit.update_participant(node, room, identity, grant) do
            :ok -> :ok
            {:error, _} -> LiveKit.remove_participant(node, room, identity)
          end
        end)

      Map.put(conn, :grant_task, task)
    else
      Voice.async(fn -> LiveKit.update_participant(node, room, identity, grant) end)
      conn
    end
  end

  # --- Снимок ---

  @doc "Подтверждённые подключения в каналах, которые человек видит (снимок места)."
  @spec states_for(Kitsulan.Voice.Place.state(), module(), non_neg_integer()) :: [map()]
  def states_for(state, place, viewer) do
    for {_id, conn} <- state.voice.by_id,
        conn.confirmed,
        place.visible?(state, viewer, conn.channel_id),
        do: place.view(state, conn)
  end

  # --- Общее ---

  # Показ экрана кончился — его превью уходит. Канал подключения без узла звонка (принят сверкой,
  # канал опустел и снова занят) — получает его узел.
  defp put(state, conn) do
    previews =
      if conn[:self_stream] and
           match?(
             %{channel_id: channel} when channel == conn.channel_id,
             state.voice.by_id[conn.connection_id]
           ),
         do: state.voice.previews,
         else: Map.delete(state.voice.previews, conn.connection_id)

    calls =
      if conn[:node],
        do: Map.put_new(state.voice.calls, conn.channel_id, conn.node),
        else: state.voice.calls

    put_voice(state, %{
      state.voice
      | by_id: Map.put(state.voice.by_id, conn.connection_id, conn),
        previews: previews,
        calls: calls
    })
  end

  defp put_voice(state, voice), do: %{state | voice: voice}

  # Снять подключение. `:ended` — закончило ядро: убрать из LiveKit, имя не принимать 15 минут;
  # `:gone` — LiveKit его уже не знает. Удержанное для входа (Р369) LiveKit и не знал.
  defp drop(state, place, connection_id, how) do
    case Map.pop(state.voice.by_id, connection_id) do
      {nil, _} ->
        state

      {conn, rest} ->
        how = if conn[:reserved], do: :gone, else: how

        voice = %{
          state.voice
          | by_id: rest,
            previews: Map.delete(state.voice.previews, connection_id)
        }

        voice =
          if how == :ended do
            remove_from_livekit(state, place, conn)
            now = System.monotonic_time(:millisecond)
            ended = Map.reject(voice.ended, fn {_id, until} -> until < now end)
            %{voice | ended: Map.put(ended, connection_id, now + @ended_ms)}
          else
            voice
          end

        state = state |> put_voice(voice) |> unpin_empty()
        Voice.release(conn.user_id, connection_id)
        if conn.confirmed, do: broadcast_left(state, place, conn, conn.channel_id)
        state
    end
  end

  defp ended?(state, connection_id) do
    case state.voice.ended[connection_id] do
      nil -> false
      until -> until >= System.monotonic_time(:millisecond)
    end
  end

  defp remove_from_livekit(state, place, conn) do
    room = Voice.room(place.place(state), conn.channel_id)
    identity = Voice.identity(conn.user_id, conn.connection_id)
    node = Nodes.get(conn[:node])
    Voice.async(fn -> LiveKit.remove_participant(node, room, identity) end)
  end

  # --- Рассылка ---

  # То, что видно другим, — чтобы `recheck` рассылал только изменения.
  defp shown(view),
    do:
      {view.mute, view.deaf, view.suppress, view[:stage_id], view[:stage_topic],
       view[:request_to_speak_ms]}

  # Разослать подключение и запомнить, что видно другим.
  defp broadcast(state, place, conn) do
    view = place.view(state, conn)
    message = {:voice_state, view}

    place.deliver(state, fn viewer ->
      if viewer == conn.user_id or place.visible?(state, viewer, conn.channel_id), do: message
    end)

    put(state, %{conn | shown: shown(view)})
  end

  defp broadcast_left(state, place, conn, channel_id) do
    message = {:voice_state, left(place.view(state, conn))}

    # Канала уже нет — сказать всем: по самому уходу ничего не узнать.
    if place.channel?(state, channel_id) do
      place.deliver(state, fn viewer ->
        if viewer == conn.user_id or place.visible?(state, viewer, channel_id), do: message
      end)
    else
      place.deliver(state, fn _viewer -> message end)
    end
  end

  defp broadcast_move(state, place, conn, old_channel) do
    view = place.view(state, conn)
    left = left(view)

    place.deliver(state, fn viewer ->
      cond do
        viewer == conn.user_id or place.visible?(state, viewer, conn.channel_id) ->
          {:voice_state, view}

        place.visible?(state, viewer, old_channel) ->
          {:voice_state, left}

        true ->
          nil
      end
    end)

    put(state, %{conn | shown: shown(view)})
  end

  defp left(view),
    do:
      Map.drop(%{view | channel_id: 0, user: nil, member: nil}, [
        :stage_id,
        :stage_topic,
        :request_to_speak_ms
      ])
end
