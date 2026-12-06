defmodule Kitsulan.Voice.E2E do
  @moduledoc """
  Журнал зашифрованного звонка (Ш7д, Р324–Р327) — в процессе места голоса, рядом с подключениями
  (`Kitsulan.Voice.Connections`, поле `chains` их состояния): журнал на голосовой канал, пока в нём
  кто-то есть. Без базы (Р326): после перезапуска ядра журнал начинается заново.

  Ядро ключей не знает. Оно проверяет блоки и рассылки сверки тем же крейтом, что и клиенты
  (`Kitsulan.Voice.E2E.Native`), упорядочивает их и раздаёт сессиям людей, чьи подключения в
  канале (`{:call_chain, вид}` → `CallChainUpdated`). Поверх проверок tde2e — свои правила, кто что
  может:

  **Участник журнала — подключение** (Р369): id участника — номер голосового подключения, так
  у человека с несколькими устройствами в звонке у каждого свой ключ; имя участника LiveKit
  (`user_<человек>_<подключение>`) прямо называет участника журнала. Подключение помнит своего
  участника (`e2e_id`). Клиент до Р369 входит участником-человеком (id человека) — ещё один выпуск
  это принимается: такое подключение у человека в канале одно, новое выбивает прежнее.

  - **вход** — блок «вхожу сам» (нулевой, если журнала нет): в составе добавлен или заменён только
    сам входящий — с правами «добавлять и убирать», версии 2 и тем ключом, которым блок подписан;
    права не-участников — «добавлять и убирать», как у клиентов Telegram. Версия 2 (Р366) — у
    участника ключ ML-KEM-768, ключ группы раздаётся гибридно (X25519 и ML-KEM), ключ эпохи
    привязан к хешу блока; клиент до Р366 (версия 1) не входит — `:e2e_required`, иначе звонок
    откатился бы к одной классике. Кадр `UpdateVoiceState` при входе (до токена LiveKit; новое
    подключение — вторым кадром, после того как узнало свой номер) или `ApplyCallBlock` от уже
    подключённого;
  - **уборка** — блок участника, подписанный его ключом из журнала: состав прежний без тех, чьих
    подключений в канале нет (`departed`), общий ключ новый;
  - **рассылки сверки** — от своего имени, участнику журнала с подключением в канале.

  Блоки и рассылки от уже подключённого (`ApplyCallBlock`, `SendCallBroadcast`) пишет только
  подключение, которое сейчас в звонке (Р368): номер подключения человека в этом канале. Такого
  подключения уже нет, а у человека в канале есть другие — отказ `:voice_connection_replaced`
  (подключение закончилось: выход, отключили с другого устройства). Номер 0 — клиент до Р368: его
  подключение — то, где участник — человек.
  """

  alias Kitsulan.Error
  alias Kitsulan.Voice
  alias Kitsulan.Voice.E2E.Native

  # Сколько последних блоков держать: отставшему дальше — войти заново. У звонка на 200 участников
  # (блок ~475 КиБ, Р366) — до ~15 МиБ памяти.
  @keep_blocks 32
  # Предел блока: участник с ключом ML-KEM и шифртекстом — около 2,4 КБ (Р366), 200 участников —
  # около 475 КиБ. Кадр шлюза и тело ConnectRPC — до 1 МиБ.
  @max_block_bytes 512 * 1024
  # Рассылка сверки — около 200 байт.
  @max_broadcast_bytes 1024
  # Права участника и не-участников — «добавлять и убирать».
  @permissions 3
  # Версия участника: 2 — постквантовая раздача ключа (Р366).
  @version 2

  @typedoc """
  Журнал канала: ресурс NIF, состав после последнего блока и кто в нём, но без подключения в
  канале (последнее, что ушло сессиям).
  """
  @type chain :: %{
          ref: Native.chain(),
          participants: [Native.participant()],
          departed: [integer()]
        }

  @typedoc """
  Проверенный вход: канал, журнал, блок и участник журнала, которым входит подключение; записать
  после того, как подключение принято (`commit/4`).
  """
  @type pending :: {non_neg_integer(), chain(), binary(), integer()} | nil

  @doc """
  Вход в канал кадром `UpdateVoiceState` с блоком `block`: подключение `connection_id` (своё — в
  другой канал или удержанное, Р369) или новое (`nil`). Звонок не шифруется — `nil`; новое
  подключение без блока — `:reserve`: место удержать, номер — клиенту; иначе блок проверен и ждёт
  записи (`commit/4`). Неверный блок — `:e2e_required`, не поверх последнего — `:e2e_stale`.
  Участник журнала — подключение или, у клиента до Р369, человек.
  """
  @spec check_entry(
          map(),
          module(),
          non_neg_integer(),
          non_neg_integer() | nil,
          non_neg_integer(),
          binary()
        ) :: {:ok, pending() | :reserve} | {:error, :e2e_required | :e2e_stale}
  def check_entry(state, place, user_id, connection_id, channel_id, block) do
    cond do
      not place.e2ee?(state, channel_id) ->
        {:ok, nil}

      block == "" and connection_id == nil ->
        {:ok, :reserve}

      true ->
        chain = chain(state, channel_id)

        case check_join(chain, List.wrap(connection_id) ++ [user_id], block) do
          {:ok, id} -> {:ok, {channel_id, chain, block, id}}
          {:error, :stale} -> {:error, :e2e_stale}
          {:error, _} -> {:error, :e2e_required}
        end
    end
  end

  @doc "Участник журнала, которым входит проверенный вход."
  @spec participant(pending()) :: integer() | nil
  def participant({_channel_id, _chain, _block, id}), do: id
  def participant(nil), do: nil

  @doc "Записать проверенный вход подключения `connection_id` и раздать блок."
  @spec commit(map(), module(), pending(), non_neg_integer()) :: map()
  def commit(state, _place, nil, _connection_id), do: state

  def commit(state, place, {channel_id, chain, block, id}, connection_id) do
    state = bind(state, connection_id, id)
    {:ok, {info, server_block}} = Native.apply_block(chain.ref, block)
    applied(state, place, channel_id, chain, info, server_block)
  end

  @doc """
  Блок от того, кто уже подключён к звонку (`ApplyCallBlock`): сам входит в журнал с новым ключом
  или убирает ушедших.
  """
  @spec apply_block(
          map(),
          module(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          binary()
        ) :: {:ok, map()} | {:error, Error.t()}
  def apply_block(state, place, user_id, connection_id, channel_id, block) do
    with :ok <- encrypted(state, place, channel_id),
         {:ok, conn} <- writer(state, user_id, connection_id, channel_id) do
      chain = chain(state, channel_id)

      result =
        case check_join(chain, join_ids(state, conn), block) do
          {:ok, id} ->
            {:ok, id}

          {:error, :stale} ->
            {:error, :stale}

          {:error, _} ->
            with :ok <- check_removal(state, chain, conn, channel_id, block), do: {:ok, nil}
        end

      case result do
        {:ok, id} ->
          state = if id, do: bind(state, conn.connection_id, id), else: state
          {:ok, {info, server_block}} = Native.apply_block(chain.ref, block)
          {:ok, applied(state, place, channel_id, chain, info, server_block)}

        {:error, :stale} ->
          {last, _} = Native.heights(chain.ref)

          {:error,
           Error.new(:conflict, "журнал звонка ушёл вперёд: высота #{last}",
             reason: :version_changed,
             params: %{version: last}
           )}

        {:error, _} ->
          {:error, invalid("block", "блок журнала звонка не подходит")}
      end
    end
  end

  @doc "Рассылка сверки эмодзи участника (`SendCallBroadcast`)."
  @spec broadcast(
          map(),
          module(),
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          binary()
        ) :: {:ok, map()} | {:error, Error.t()}
  def broadcast(state, place, user_id, connection_id, channel_id, message) do
    with :ok <- encrypted(state, place, channel_id),
         {:ok, conn} <- writer(state, user_id, connection_id, channel_id),
         %{} = chain <- state.voice.chains[channel_id] || {:error, not_member()},
         id = conn[:e2e_id],
         :ok <- if(id != nil and member?(chain, id), do: :ok, else: {:error, not_member()}),
         :ok <- size(message, @max_broadcast_bytes, "broadcast") do
      case Native.apply_broadcast(chain.ref, id, message) do
        {:ok, nil} ->
          {:ok, state}

        {:ok, {number, server}} ->
          {last, _} = Native.heights(chain.ref)
          send_chain(state, place, channel_id, chain, [], last + 1, [server], number)
          {:ok, state}

        {:error, _} ->
          {:error, invalid("broadcast", "рассылка сверки не подходит")}
      end
    end
  end

  @doc """
  Журнал для `viewer` (`GetCallChain`): тому, кого место пускает в канал, или кто уже в звонке.
  `from_height` -1 — только последний блок; `from_broadcast` -1 — без рассылок.
  """
  @spec view(map(), module(), non_neg_integer(), non_neg_integer(), integer(), integer()) ::
          {:ok, map()} | {:error, Error.t()}
  def view(state, place, viewer, channel_id, from_height, from_broadcast) do
    cond do
      not (MapSet.member?(users_in(state, channel_id), viewer) or
               place.admits?(state, viewer, channel_id)) ->
        {:error, Error.new(:permission_denied, "нет доступа к звонку")}

      not place.e2ee?(state, channel_id) ->
        {:ok, empty_view(false)}

      true ->
        case state.voice.chains[channel_id] do
          nil ->
            {:ok, empty_view(true)}

          chain ->
            {last, next_broadcast} = Native.heights(chain.ref)

            {height, blocks} =
              Native.blocks(chain.ref, if(from_height < 0, do: last, else: from_height))

            {offset, broadcasts} =
              if from_broadcast < 0,
                do: {next_broadcast, []},
                else: Native.broadcasts(chain.ref, from_broadcast)

            {:ok,
             %{
               e2ee: true,
               last_height: last,
               blocks: blocks,
               height: height,
               broadcasts: broadcasts,
               broadcast_offset: offset,
               departed: chain.departed
             }}
        end
    end
  end

  @doc """
  После изменения подключений: журнал канала, где никого не осталось (удержанные для входа не в
  счёт, Р369), — прочь; кто в журнале, но без подключения в канале (`departed`), — сказать
  оставшимся, если это изменилось.
  """
  @spec sync(map(), module()) :: map()
  def sync(%{voice: %{chains: chains}} = state, _place) when map_size(chains) == 0, do: state

  def sync(state, place) do
    Enum.reduce(state.voice.chains, state, fn {channel_id, chain}, state ->
      cond do
        not Enum.any?(conns_in(state, channel_id), &(not Map.get(&1, :reserved, false))) ->
          put_chains(state, Map.delete(state.voice.chains, channel_id))

        (departed = departed(chain, live_ids(state, channel_id))) != chain.departed ->
          chain = %{chain | departed: departed}
          state = put_chains(state, Map.put(state.voice.chains, channel_id, chain))
          {last, next_broadcast} = Native.heights(chain.ref)
          send_chain(state, place, channel_id, chain, [], last + 1, [], next_broadcast)
          state

        true ->
          state
      end
    end)
  end

  # --- Правила ---

  # Вход: добавлен или заменён только сам входящий — участником с одним из id `ids` (подключение
  # или, у клиента до Р369, человек), его ключом, с правами и версией по правилам. Ответ — id
  # участника.
  defp check_join(chain, ids, block) do
    with :ok <- size(block, @max_block_bytes, "block"),
         {:ok, info} <- check(chain, block) do
      signer = info.signer

      Enum.find_value(ids, {:error, :invalid}, fn id ->
        {own, rest} = Enum.split_with(info.participants, &(elem(&1, 0) == id))
        others = Enum.reject(chain.participants, &(elem(&1, 0) == id))

        if info.external_permissions == @permissions and
             match?([{_, @permissions, ^signer, @version}], own) and
             Enum.sort(rest) == Enum.sort(others),
           do: {:ok, id}
      end)
    end
  end

  # Кем подключение может войти в журнал: собой; человеком (клиент до Р369) — если этим участником
  # не занято другое его подключение в канале.
  defp join_ids(state, conn) do
    taken? =
      Enum.any?(
        conns_in(state, conn.channel_id),
        &(&1.connection_id != conn.connection_id and &1[:e2e_id] == conn.user_id)
      )

    if taken?, do: [conn.connection_id], else: [conn.connection_id, conn.user_id]
  end

  # Уборка: подписал участник этого подключения своим ключом из журнала; состав — прежний без тех,
  # чьих подключений в канале нет.
  defp check_removal(state, chain, conn, channel_id, block) do
    with {:ok, info} <- check(chain, block) do
      live = live_ids(state, channel_id)
      removed = chain.participants -- info.participants

      if info.external_permissions == @permissions and
           List.keyfind(chain.participants, conn[:e2e_id], 0) |> signed_by?(info.signer) and
           Enum.all?(info.participants, &(&1 in chain.participants)) and
           removed != [] and
           Enum.all?(removed, fn {id, _, _, _} -> not MapSet.member?(live, id) end),
         do: :ok,
         else: {:error, :invalid}
    end
  end

  defp signed_by?({_, _, key, _}, signer), do: key == signer
  defp signed_by?(nil, _signer), do: false

  defp check(chain, block) do
    case Native.check_block(chain.ref, block) do
      {:ok, info} -> {:ok, info}
      {:error, {:stale, _}} -> {:error, :stale}
      {:error, _} -> {:error, :invalid}
    end
  end

  defp size(bytes, max, _field) when byte_size(bytes) > 0 and byte_size(bytes) <= max, do: :ok
  defp size(_bytes, _max, field), do: {:error, invalid(field, "нужен блок журнала звонка")}

  defp encrypted(state, place, channel_id) do
    if place.e2ee?(state, channel_id),
      do: :ok,
      else: {:error, invalid("call", "звонок не шифруется", :not_allowed)}
  end

  # Подключение, которое пишет в журнал (Р368, Р369): подключение человека в канале с этим номером.
  # Подключений человека в канале нет — NOT_FOUND: ядро могло перезапуститься и ещё не свериться с
  # LiveKit, клиент подождёт. Есть, но не это — оно закончилось. Номер 0 — клиент до Р368: его
  # подключение — то, где участник — человек.
  defp writer(state, user_id, connection_id, channel_id) do
    own =
      for conn <- conns_in(state, channel_id),
          conn.user_id == user_id,
          not Map.get(conn, :reserved, false),
          do: conn

    cond do
      own == [] ->
        {:error, Error.new(:not_found, "вы не в этом звонке")}

      connection_id == 0 ->
        {:ok, Enum.find(own, hd(own), &(&1[:e2e_id] == user_id))}

      conn = Enum.find(own, &(&1.connection_id == connection_id)) ->
        {:ok, conn}

      true ->
        {:error,
         Error.new(:failed_precondition, "это подключение к звонку закончилось",
           reason: :voice_connection_replaced
         )}
    end
  end

  defp member?(chain, id), do: List.keymember?(chain.participants, id, 0)

  defp not_member, do: Error.new(:not_found, "вас нет в журнале звонка")

  defp invalid(field, text, reason \\ :wrong), do: Error.invalid(field, text, reason: reason)

  # --- Состояние и рассылка ---

  defp chain(state, channel_id) do
    state.voice.chains[channel_id] ||
      %{ref: Native.new(@keep_blocks), participants: [], departed: []}
  end

  defp applied(state, place, channel_id, chain, info, server_block) do
    chain = %{chain | participants: info.participants}
    chain = %{chain | departed: departed(chain, live_ids(state, channel_id))}
    state = put_chains(state, Map.put(state.voice.chains, channel_id, chain))
    {_last, next_broadcast} = Native.heights(chain.ref)
    send_chain(state, place, channel_id, chain, [server_block], info.height, [], next_broadcast)
    state
  end

  defp departed(chain, live) do
    for {id, _, _, _} <- chain.participants, not MapSet.member?(live, id), do: id
  end

  defp conns_in(state, channel_id),
    do: for({_id, %{channel_id: ^channel_id} = conn} <- state.voice.by_id, do: conn)

  # Участники журнала, чьи подключения в канале: подключение — своим номером и участником, которым
  # вошло (у клиента до Р369 — человек).
  defp live_ids(state, channel_id) do
    for conn <- conns_in(state, channel_id),
        id <- [conn.connection_id, conn[:e2e_id]],
        id != nil,
        into: MapSet.new(),
        do: id
  end

  defp users_in(state, channel_id),
    do: MapSet.new(conns_in(state, channel_id), & &1.user_id)

  # Подключение вошло в журнал участником `id`.
  defp bind(state, connection_id, id) do
    case state.voice.by_id[connection_id] do
      nil ->
        state

      conn ->
        by_id = Map.put(state.voice.by_id, connection_id, Map.put(conn, :e2e_id, id))
        %{state | voice: %{state.voice | by_id: by_id}}
    end
  end

  defp put_chains(state, chains), do: %{state | voice: %{state.voice | chains: chains}}

  defp send_chain(state, place, channel_id, chain, blocks, height, broadcasts, offset) do
    users = users_in(state, channel_id)

    message =
      {:call_chain,
       %{
         guild_id: Voice.guild_id(place.place(state)),
         channel_id: channel_id,
         blocks: blocks,
         height: height,
         broadcasts: broadcasts,
         broadcast_offset: offset,
         departed: chain.departed
       }}

    place.deliver(state, fn viewer -> if MapSet.member?(users, viewer), do: message end)
  end

  defp empty_view(e2ee) do
    %{
      e2ee: e2ee,
      last_height: -1,
      blocks: [],
      height: 0,
      broadcasts: [],
      broadcast_offset: 0,
      departed: []
    }
  end
end
