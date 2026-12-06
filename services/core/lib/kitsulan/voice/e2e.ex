defmodule Kitsulan.Voice.E2E do
  @moduledoc """
  Журнал зашифрованного звонка (Ш7д, Р324–Р327) — в процессе места голоса, рядом с подключениями
  (`Kitsulan.Voice.Connections`, поле `chains` их состояния): журнал на голосовой канал, пока в нём
  кто-то есть. Без базы (Р326): после перезапуска ядра журнал начинается заново.

  Ядро ключей не знает. Оно проверяет блоки и рассылки сверки тем же крейтом, что и клиенты
  (`Kitsulan.Voice.E2E.Native`), упорядочивает их и раздаёт сессиям людей, чьи подключения в
  канале (`{:call_chain, вид}` → `CallChainUpdated`). Поверх проверок tde2e — свои правила, кто что
  может:

  - **вход** — блок «вхожу сам» (нулевой, если журнала нет): в составе добавлен или заменён только
    сам входящий — с правами «добавлять и убирать», версии 2 и тем ключом, которым блок подписан;
    права не-участников — «добавлять и убирать», как у клиентов Telegram. Версия 2 (Р366) — у
    участника ключ ML-KEM-768, ключ группы раздаётся гибридно (X25519 и ML-KEM), ключ эпохи
    привязан к хешу блока; клиент до Р366 (версия 1) не входит — `:e2e_required`, иначе звонок
    откатился бы к одной классике. Кадр `UpdateVoiceState` при входе (до токена LiveKit) или
    `ApplyCallBlock` от уже подключённого;
  - **уборка** — блок участника, подписанный его ключом из журнала: состав прежний без тех, у кого
    в канале нет подключения (`departed`), общий ключ новый;
  - **рассылки сверки** — от своего имени, участнику журнала с подключением в канале.

  Блоки и рассылки от уже подключённого (`ApplyCallBlock`, `SendCallBroadcast`) пишет только
  устройство, которое сейчас в звонке (Р368): номер его голосового подключения — текущее подключение
  человека в канале. Другое устройство того же человека — отказ `:voice_connection_replaced`: иначе оно
  вошло бы в журнал своим ключом и вытеснило бы ключ того, кто в звонке. Номер 0 — клиент до Р368:
  хватает любого подключения человека в канале.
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

  @typedoc "Проверенный вход: записать после того, как подключение принято (`commit/3`)."
  @type pending :: {non_neg_integer(), chain(), binary()} | nil

  @doc """
  Вход `user_id` в канал кадром `UpdateVoiceState` с блоком `block`: звонок не шифруется — `nil`;
  шифруется — блок проверен и ждёт записи (`commit/3`). Без блока или с неверным —
  `:e2e_required`, не поверх последнего — `:e2e_stale`.
  """
  @spec check_entry(map(), module(), non_neg_integer(), non_neg_integer(), binary()) ::
          {:ok, pending()} | {:error, :e2e_required | :e2e_stale}
  def check_entry(state, place, user_id, channel_id, block) do
    if place.e2ee?(state, channel_id) do
      chain = chain(state, channel_id)

      case check_join(chain, user_id, block) do
        :ok -> {:ok, {channel_id, chain, block}}
        {:error, :stale} -> {:error, :e2e_stale}
        {:error, _} -> {:error, :e2e_required}
      end
    else
      {:ok, nil}
    end
  end

  @doc "Записать проверенный вход и раздать блок."
  @spec commit(map(), module(), pending()) :: map()
  def commit(state, _place, nil), do: state

  def commit(state, place, {channel_id, chain, block}) do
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
         :ok <- in_call(state, user_id, connection_id, channel_id) do
      chain = chain(state, channel_id)

      result =
        case check_join(chain, user_id, block) do
          :ok -> :ok
          {:error, :stale} -> {:error, :stale}
          {:error, _} -> check_removal(state, chain, user_id, channel_id, block)
        end

      case result do
        :ok ->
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
         :ok <- in_call(state, user_id, connection_id, channel_id),
         %{} = chain <- state.voice.chains[channel_id] || {:error, not_member()},
         :ok <- if(member?(chain, user_id), do: :ok, else: {:error, not_member()}),
         :ok <- size(message, @max_broadcast_bytes, "broadcast") do
      case Native.apply_broadcast(chain.ref, user_id, message) do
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
      not (in_call(state, viewer, 0, channel_id) == :ok or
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
  После изменения подключений: журнал канала, где никого не осталось, — прочь; кто в журнале, но
  без подключения в канале (`departed`), — сказать оставшимся, если это изменилось.
  """
  @spec sync(map(), module()) :: map()
  def sync(%{voice: %{chains: chains}} = state, _place) when map_size(chains) == 0, do: state

  def sync(state, place) do
    Enum.reduce(state.voice.chains, state, fn {channel_id, chain}, state ->
      users = users_in(state, channel_id)

      cond do
        MapSet.size(users) == 0 ->
          put_chains(state, Map.delete(state.voice.chains, channel_id))

        (departed = departed(chain, users)) != chain.departed ->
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

  # Вход: добавлен или заменён только сам входящий, его ключом, с правами и версией по правилам.
  defp check_join(chain, user_id, block) do
    with :ok <- size(block, @max_block_bytes, "block"),
         {:ok, info} <- check(chain, block) do
      {own, rest} = Enum.split_with(info.participants, &(elem(&1, 0) == user_id))
      others = Enum.reject(chain.participants, &(elem(&1, 0) == user_id))
      signer = info.signer

      if info.external_permissions == @permissions and
           match?([{_, @permissions, ^signer, @version}], own) and
           Enum.sort(rest) == Enum.sort(others),
         do: :ok,
         else: {:error, :invalid}
    end
  end

  # Уборка: подписал участник своим ключом из журнала; состав — прежний без тех, у кого нет
  # подключения в канале.
  defp check_removal(state, chain, user_id, channel_id, block) do
    with {:ok, info} <- check(chain, block) do
      users = users_in(state, channel_id)
      removed = chain.participants -- info.participants

      if info.external_permissions == @permissions and
           List.keyfind(chain.participants, user_id, 0) |> signed_by?(info.signer) and
           Enum.all?(info.participants, &(&1 in chain.participants)) and
           removed != [] and
           Enum.all?(removed, fn {id, _, _, _} -> not MapSet.member?(users, id) end),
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

  # Подключения человека в канале нет — NOT_FOUND: ядро могло перезапуститься и ещё не свериться с
  # LiveKit, клиент подождёт. Есть, но другое — звонок у человека на другом устройстве (Р368).
  defp in_call(state, user_id, connection_id, channel_id) do
    own = for {id, %{user_id: ^user_id, channel_id: ^channel_id}} <- state.voice.by_id, do: id

    cond do
      own == [] ->
        {:error, Error.new(:not_found, "вы не в этом звонке")}

      connection_id == 0 or connection_id in own ->
        :ok

      true ->
        {:error,
         Error.new(:failed_precondition, "звонок идёт на другом устройстве",
           reason: :voice_connection_replaced
         )}
    end
  end

  defp member?(chain, user_id), do: List.keymember?(chain.participants, user_id, 0)

  defp not_member, do: Error.new(:not_found, "вас нет в журнале звонка")

  defp invalid(field, text, reason \\ :wrong), do: Error.invalid(field, text, reason: reason)

  # --- Состояние и рассылка ---

  defp chain(state, channel_id) do
    state.voice.chains[channel_id] ||
      %{ref: Native.new(@keep_blocks), participants: [], departed: []}
  end

  defp applied(state, place, channel_id, chain, info, server_block) do
    users = users_in(state, channel_id)
    participants = info.participants
    chain = %{chain | participants: participants}
    chain = %{chain | departed: departed(chain, users)}
    state = put_chains(state, Map.put(state.voice.chains, channel_id, chain))
    {_last, next_broadcast} = Native.heights(chain.ref)
    send_chain(state, place, channel_id, chain, [server_block], info.height, [], next_broadcast)
    state
  end

  defp departed(chain, users) do
    for {id, _, _, _} <- chain.participants, not MapSet.member?(users, id), do: id
  end

  defp users_in(state, channel_id) do
    for {_id, %{channel_id: ^channel_id, user_id: user_id}} <- state.voice.by_id,
        into: MapSet.new(),
        do: user_id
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
