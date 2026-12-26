defmodule Kitsulan.Direct do
  @moduledoc """
  Личные заметки (канал с id владельца) и каналы 1:1 в пределах инстанса (direct.v1, Р25).

  Для сообщений действуют дружба и общие сообщества с разрешёнными ЛС (Р388).
  Без дружбы и общих сообществ новый канал открываем только если получатель
  разрешил такой звонок. Иначе возвращаем NOT_FOUND (Р50). В существующем
  канале история остаётся доступной даже при запрете новых сообщений.

  Изменения канала идут через его процесс (`Kitsulan.Direct.Server`), как
  у гильдии (Р37). Здесь — открытие канала и то, что читается без процесса.
  """

  import Ecto.Query

  alias Kitsulan.{Account, Error, Repo, Snowflake}
  alias Kitsulan.Direct.{Channel, Commands, Participant, Server}
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.{ChannelState, Stream}

  @type view :: %{
          participant: Participant.t(),
          peer: User.t(),
          can_send: boolean(),
          state: ChannelState.t()
        }

  @doc "Скрыть диалог для одного участника, сохранив историю."
  def close(user_id, channel_id), do: Server.run(channel_id, {Commands, :close, [user_id]})

  @doc "Личное закрепление доступно только участнику, уже видящему канал."
  def set_pin(user_id, channel_id, pinned) do
    # Account.change блокирует одну строку на все устройства и каналы пользователя.
    Account.change(user_id, fn _version ->
      visible =
        from p in Participant,
          where:
            p.user_id == ^user_id and p.channel_id == ^channel_id and p.visible and
              p.user_id != p.peer_id

      if Repo.exists?(visible) do
        {_, ids} = Account.head(user_id)

        if pinned == channel_id in ids do
          {:error, :unchanged}
        else
          updated = if pinned, do: ids ++ [channel_id], else: List.delete(ids, channel_id)

          Repo.query!("UPDATE account_states SET pinned_direct_ids = $2 WHERE user_id = $1", [
            user_id,
            updated
          ])

          {:ok, updated}
        end
      else
        {:error, Error.new(:not_found, "канал не найден")}
      end
    end)
    |> case do
      {:ok, ids, version} ->
        Phoenix.PubSub.broadcast(
          Kitsulan.PubSub,
          "user:#{user_id}",
          {:direct_pins_updated, version, ids}
        )

        Account.announce(user_id, version)

      {:error, :unchanged} ->
        :ok

      {:error, _} = error ->
        error
    end
  end

  @doc "Открыть канал или вернуть открытый; открывшему — `DirectChannelCreated` на все устройства."
  @spec open(non_neg_integer(), non_neg_integer()) :: {:ok, view()} | {:error, Error.t()}
  def open(user_id, peer_id) do
    case Repo.get_by(Participant, user_id: user_id, peer_id: peer_id) do
      %Participant{channel_id: channel_id} ->
        Server.run(channel_id, {Commands, :reveal, [user_id]})

      nil ->
        if user_id != peer_id and
             may_open?(user_id, peer_id) and
             Repo.exists?(from u in User, where: u.id == ^peer_id),
           do: create(user_id, peer_id),
           else: {:error, Error.new(:not_found, "пользователь не найден")}
    end
  end

  def bot_access(a, b) do
    [[allowed]] = Repo.query!("SELECT bot_dm_access($1, $2)", [a, b]).rows
    allowed
  end

  defp may_open?(a, b) do
    case bot_access(a, b) do
      nil ->
        shared_guild?(a, b) or Kitsulan.Relationships.Friends.friends?(a, b) or
          Kitsulan.Direct.Privacy.can_call?(a, b)

      allowed ->
        allowed
    end
  end

  def check_call(channel_id, user_id) do
    case Repo.get_by(Participant, channel_id: channel_id, user_id: user_id) do
      nil ->
        Server.run(channel_id, {Kitsulan.Direct.Call, :check_group, [user_id]})

      me ->
        {:ok, Kitsulan.Direct.Privacy.can_call?(user_id, me.peer_id)}
    end
  end

  # Поток, канал пары и две строки участников; одновременное открытие с двух
  # сторон упрётся в уникальность пары — тогда канал уже есть.
  defp create(user_id, peer_id) do
    now = DateTime.utc_now()
    id = Snowflake.next_id()

    result =
      Repo.transaction(fn ->
        Stream.insert!(id, :direct)
        Repo.insert!(Channel.pair(id, user_id, peer_id))

        # Открывшему канал виден сразу — строка потока его аккаунта (Р87);
        # собеседнику — с первого сообщения (`Commands.send`).
        version = Account.bump!(user_id)

        for {who, with, visible, version} <- [
              {user_id, peer_id, true, version},
              {peer_id, user_id, false, 0}
            ] do
          Repo.insert!(%Participant{
            channel_id: id,
            user_id: who,
            peer_id: with,
            visible: visible,
            joined_at: now,
            version: version
          })
        end

        version
      end)

    case result do
      {:ok, version} ->
        view = view(Repo.get_by!(Participant, channel_id: id, user_id: user_id))
        announce(user_id, view)
        Account.announce(user_id, version)
        {:ok, view}

      {:error, _} ->
        open(user_id, peer_id)
    end
  rescue
    Ecto.ConstraintError -> open(user_id, peer_id)
  end

  @doc "Вид канала глазами участника: голова канала и `can_send` — одним запросом, собеседник — из кеша."
  @spec view(Participant.t()) :: view()
  def view(%Participant{} = participant) do
    [view] =
      views(
        from p in Participant,
          where: p.channel_id == ^participant.channel_id and p.user_id == ^participant.user_id
      )

    view
  end

  @doc "Видимые пользователю каналы — для `Ready`: одним запросом, собеседники — из кеша карточек (Р311 шаг 5)."
  @spec list(non_neg_integer()) :: [view()]
  def list(user_id), do: views(from p in Participant, where: p.user_id == ^user_id and p.visible)

  defp views(participants) do
    rows =
      Repo.all(
        from p in participants,
          left_join: s in ChannelState,
          on: s.channel_id == p.channel_id,
          select:
            {p, s,
             p.user_id == p.peer_id or
               fragment(
                 "COALESCE(bot_dm_access(?, ?), direct_can_send(?, ?))",
                 p.user_id,
                 p.peer_id,
                 p.user_id,
                 p.peer_id
               )}
      )

    peers =
      rows
      |> Enum.map(fn {p, _, _} -> p.peer_id end)
      |> Kitsulan.Messages.Store.users()
      |> Map.new(&{&1.id, &1})

    for {participant, state, can_send} <- rows do
      %{
        participant: participant,
        peer: Map.fetch!(peers, participant.peer_id),
        can_send: can_send,
        state:
          state || %ChannelState{channel_id: participant.channel_id, pts: 0, last_message_id: 0}
      }
    end
  end

  @doc """
  Что показать пользователю: есть дружба или общая гильдия и он сам не заблокировал
  собеседника. Блокировку со стороны собеседника поле не выдаёт. Функция базы
  `direct_can_send` — один запрос.
  """
  @spec can_send?(non_neg_integer(), non_neg_integer()) :: boolean()
  def can_send?(user_id, peer_id), do: Map.fetch!(can_send_many(user_id, [peer_id]), peer_id)

  @doc "`can_send?/2` со многими собеседниками разом — для пересчёта в сессии: один запрос."
  @spec can_send_many(non_neg_integer(), [non_neg_integer()]) :: %{non_neg_integer() => boolean()}
  def can_send_many(_user_id, []), do: %{}

  def can_send_many(user_id, peer_ids) do
    %{rows: rows} =
      Repo.query!(
        "SELECT p, p = $1 OR COALESCE(bot_dm_access($1,p),direct_can_send($1, p)) FROM unnest($2::bigint[]) AS p",
        [user_id, Enum.uniq(peer_ids)]
      )

    Map.new(rows, fn [peer_id, can_send] -> {peer_id, can_send} end)
  end

  @doc """
  Дойдёт ли сообщение: учитываются входящие ограничения получателя и блокировки обоих —
  функцией базы `direct_deliverable`, одним запросом.
  """
  @spec deliverable?(non_neg_integer(), non_neg_integer()) :: boolean()
  # Звонки и «печатает» в заметках запрещены. Текст разрешает Direct.Commands.
  def deliverable?(id, id), do: false

  def deliverable?(user_id, peer_id) do
    %{rows: [[deliverable]]} =
      Repo.query!("SELECT COALESCE(bot_dm_access($1,$2),direct_deliverable($1, $2))", [
        user_id,
        peer_id
      ])

    deliverable
  end

  @doc """
  Почему сообщение или звонок не дойдут. Общие сообщества есть, но все запретили личные сообщения от участников
  (Р364) — `:member_dms_disabled`, как у Fluxer; иначе — общий отказ. Причина зависит только от сообществ, не от
  блокировки: заблокированный её не узнает (Р25).
  """
  @spec refusal(non_neg_integer(), non_neg_integer(), String.t()) :: Error.t()
  def refusal(user_id, peer_id, text) do
    %{rows: [[shared, dm]]} =
      Repo.query!("SELECT direct_shared_guild($1, $2), direct_dm_guild($1, $2)", [
        user_id,
        peer_id
      ])

    if shared and not dm,
      do:
        Error.new(:permission_denied, "сообщество запретило личные сообщения от участников",
          reason: :member_dms_disabled
        ),
      else: Error.new(:permission_denied, text)
  end

  @doc "Есть ли у двоих общее сообщество — любое: по нему открывают личный канал (Р50)."
  @spec shared_guild?(non_neg_integer(), non_neg_integer()) :: boolean()
  def shared_guild?(a, b) do
    %{rows: [[shared]]} = Repo.query!("SELECT direct_shared_guild($1, $2)", [a, b])
    shared
  end

  @doc "Каналы пользователя с этим собеседником — для пересчёта `can_send` сессией."
  @spec channel_with(non_neg_integer(), non_neg_integer()) :: non_neg_integer() | nil
  def channel_with(user_id, peer_id) do
    Repo.one(
      from p in Participant,
        where: p.user_id == ^user_id and p.peer_id == ^peer_id and p.visible,
        select: p.channel_id
    )
  end

  # --- Звонок (Р283) ---

  @doc "Позвонить собеседнику в личном канале (`Kitsulan.Direct.Call.ring/2`)."
  @spec ring(non_neg_integer(), non_neg_integer(), [non_neg_integer()]) ::
          {:ok, map()} | {:error, Error.t()}
  def ring(channel_id, actor, targets \\ []),
    do: Server.run(channel_id, {Kitsulan.Direct.Call, :ring, [actor, targets]})

  @doc "Сменить регион текущего личного звонка (Р419)."
  def set_call_region(channel_id, actor, node_id, latencies),
    do: Server.run(channel_id, {Kitsulan.Direct.Call, :set_region, [actor, node_id, latencies]})

  @doc "Перестать звонить (`Kitsulan.Direct.Call.stop_ringing/3`)."
  @spec stop_ringing(non_neg_integer(), non_neg_integer(), [non_neg_integer()]) ::
          {:ok, map()} | {:error, Error.t()}
  def stop_ringing(channel_id, actor, user_ids),
    do: Server.run(channel_id, {Kitsulan.Direct.Call, :stop_ringing, [actor, user_ids]})

  @doc "Идущие звонки в этих личных каналах — для `Synced`."
  @spec calls([non_neg_integer()]) :: [map()]
  def calls(channel_ids), do: for(id <- channel_ids, call = Server.call_view(id), do: call)

  @doc "Личный канал этих двоих, виден он кому-то или нет (звонок, Р283), — или `nil`."
  @spec channel_between(non_neg_integer(), non_neg_integer()) :: non_neg_integer() | nil
  def channel_between(user_id, peer_id) do
    Repo.one(
      from p in Participant,
        where: p.user_id == ^user_id and p.peer_id == ^peer_id,
        select: p.channel_id
    )
  end

  @doc "Кто видит пользователя собеседником: его каналы видимы им (Р52)."
  @spec peer_viewers(non_neg_integer()) :: [non_neg_integer()]
  def peer_viewers(user_id),
    do:
      Repo.all(
        from p in Participant,
          where: p.peer_id == ^user_id and p.user_id != ^user_id and p.visible,
          select: p.user_id
      )

  @doc "Сообщить устройствам пользователя, что канал у него появился."
  def announce(user_id, view),
    do:
      Phoenix.PubSub.broadcast(
        Kitsulan.PubSub,
        "user:#{user_id}",
        {:direct_channel_created, view}
      )
end
