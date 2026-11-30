defmodule Kitsulan.Direct do
  @moduledoc """
  Личные каналы 1:1 в пределах инстанса (direct.v1, Р25).

  Написать можно тому, с кем есть общая гильдия, если никто из двоих не
  заблокировал другого. Канал остаётся, даже когда общих гильдий не
  осталось: историю читать можно, писать — нет. Открыть канал с тем, с кем
  нет ни общей гильдии, ни канала, нельзя — `NOT_FOUND`, иначе пользователей
  инстанса можно было бы перебирать (Р50).

  Изменения канала идут через его процесс (`Kitsulan.Direct.Server`), как
  у гильдии (Р37). Здесь — открытие канала и то, что читается без процесса.
  """

  import Ecto.Query

  alias Kitsulan.{Account, Error, Relationships, Repo, Snowflake}
  alias Kitsulan.Direct.{Channel, Commands, Participant, Server}
  alias Kitsulan.Guilds.Member
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.{ChannelState, Stream}

  @type view :: %{
          participant: Participant.t(),
          peer: User.t(),
          can_send: boolean(),
          state: ChannelState.t()
        }

  @doc "Открыть канал или вернуть открытый; открывшему — `DirectChannelCreated` на все устройства."
  @spec open(non_neg_integer(), non_neg_integer()) :: {:ok, view()} | {:error, Error.t()}
  def open(user_id, user_id), do: {:error, Error.invalid("user_id", "нельзя написать себе")}

  def open(user_id, peer_id) do
    case Repo.get_by(Participant, user_id: user_id, peer_id: peer_id) do
      %Participant{channel_id: channel_id} ->
        Server.run(channel_id, &Commands.reveal(&1, user_id))

      nil ->
        if shared_guild?(user_id, peer_id) and
             Repo.exists?(from u in User, where: u.id == ^peer_id),
           do: create(user_id, peer_id),
           else: {:error, Error.new(:not_found, "пользователь не найден")}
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

  @doc "Вид канала глазами участника."
  @spec view(Participant.t()) :: view()
  def view(%Participant{} = participant) do
    %{
      participant: participant,
      peer: Repo.get!(User, participant.peer_id),
      can_send: can_send?(participant.user_id, participant.peer_id),
      state:
        Repo.get(ChannelState, participant.channel_id) ||
          %ChannelState{channel_id: participant.channel_id, pts: 0, last_message_id: 0}
    }
  end

  @doc "Видимые пользователю каналы — для `Ready`."
  @spec list(non_neg_integer()) :: [view()]
  def list(user_id) do
    Repo.all(from p in Participant, where: p.user_id == ^user_id and p.visible)
    |> Enum.map(&view/1)
  end

  @doc """
  Что показать пользователю: есть общая гильдия и он сам не заблокировал
  собеседника. Блокировку со стороны собеседника поле не выдаёт.
  """
  @spec can_send?(non_neg_integer(), non_neg_integer()) :: boolean()
  def can_send?(user_id, peer_id),
    do: shared_guild?(user_id, peer_id) and peer_id not in Relationships.blocked_ids(user_id)

  @doc "Дойдёт ли сообщение: общая гильдия и никто из двоих не заблокировал другого."
  @spec deliverable?(non_neg_integer(), non_neg_integer()) :: boolean()
  def deliverable?(user_id, peer_id),
    do: shared_guild?(user_id, peer_id) and not Relationships.blocked_between?(user_id, peer_id)

  @spec shared_guild?(non_neg_integer(), non_neg_integer()) :: boolean()
  def shared_guild?(a, b) do
    Repo.exists?(
      from x in Member.of_user(a),
        join: y in Member,
        on: y.guild_id == x.guild_id,
        where: y.user_id == ^b
    )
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
  @spec ring(non_neg_integer(), non_neg_integer()) :: {:ok, map()} | {:error, Error.t()}
  def ring(channel_id, actor), do: Server.run(channel_id, &Kitsulan.Direct.Call.ring(&1, actor))

  @doc "Перестать звонить (`Kitsulan.Direct.Call.stop_ringing/3`)."
  @spec stop_ringing(non_neg_integer(), non_neg_integer(), [non_neg_integer()]) ::
          {:ok, map()} | {:error, Error.t()}
  def stop_ringing(channel_id, actor, user_ids),
    do: Server.run(channel_id, &Kitsulan.Direct.Call.stop_ringing(&1, actor, user_ids))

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
        from p in Participant, where: p.peer_id == ^user_id and p.visible, select: p.user_id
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
