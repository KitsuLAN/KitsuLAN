defmodule Kitsulan.Relationships do
  @moduledoc """
  Отношения пользователей инстанса (relationship.v1). Друзья и заявки — в `Friends` (Р386).
  Блокировку (Р25) видит только тот, кто блокирует. Собеседник видит обычное
  удаление дружбы или заявки, если она была.

  Блокировка — офлайн-действие по времени (Р23). Писателей несколько
  (устройства пользователя), поэтому время сравнивает сама база одним
  условным запросом.
  """

  import Ecto.Query

  alias Kitsulan.{Account, Error, OfflineAction, Repo}
  alias Kitsulan.Identity.User
  alias Kitsulan.Relationships.{Block, Friends}

  @spec set_blocked(non_neg_integer(), non_neg_integer(), boolean(), integer()) ::
          {:ok, %{blocked: boolean(), applied: boolean()}} | {:error, Error.t()}
  def set_blocked(user_id, user_id, _blocked, _issued_at_ms),
    do: {:error, Error.invalid("user_id", "нельзя заблокировать себя")}

  def set_blocked(user_id, target_id, blocked, issued_at_ms) do
    if Repo.exists?(from u in User, where: u.id == ^target_id) do
      issued = Kitsulan.Time.from_ms(OfflineAction.issued_at(issued_at_ms))

      # Строка потока аккаунта (Р87): не применилось (есть изменение новее) —
      # откат, версия не тратится.
      result =
        Account.change(user_id, fn version ->
          Friends.lock!(user_id, target_id)

          case Repo.insert_all(
                 Block,
                 [
                   %{
                     user_id: user_id,
                     blocked_id: target_id,
                     blocked: blocked,
                     updated_at: issued,
                     version: version
                   }
                 ],
                 on_conflict:
                   from(b in Block,
                     where: b.updated_at <= ^issued,
                     update: [set: [blocked: ^blocked, updated_at: ^issued, version: ^version]]
                   ),
                 conflict_target: [:user_id, :blocked_id]
               ) do
            {1, _} -> {:ok, blocked and Friends.remove!(user_id, target_id)}
            {0, _} -> {:error, :stale}
          end
        end)

      current = Repo.get_by!(Block, user_id: user_id, blocked_id: target_id)

      # Только устройствам того, кто блокирует; версия — следом.
      case result do
        {:ok, removed, version} ->
          if removed, do: Friends.announce(target_id, user_id)

          # Получателю не раскрываем, кто изменил блокировку.
          if Kitsulan.Direct.shared_guild?(user_id, target_id) do
            Phoenix.PubSub.broadcast(
              Kitsulan.PubSub,
              "user:#{target_id}",
              {:profile_invalidated, 0}
            )
          end

          Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user_id}", {:block_changed, current})
          Account.announce(user_id, version)

          if current.blocked do
            groups =
              Repo.all(
                from a in "direct_group_members",
                  join: b in "direct_group_members",
                  on: b.channel_id == a.channel_id,
                  where: a.user_id == ^user_id and b.user_id == ^target_id,
                  select: a.channel_id
              )

            for id <- groups, do: Kitsulan.Direct.Server.group_changed(id, {user_id, target_id})
          end

          # Звонок между ними (Р283, Р285) — закрыть.
          with true <- current.blocked,
               channel_id when is_integer(channel_id) <-
                 Kitsulan.Direct.channel_between(user_id, target_id),
               do: Kitsulan.Direct.Server.recheck(channel_id)

          {:ok, %{blocked: current.blocked, applied: true}}

        {:error, :stale} ->
          {:ok, %{blocked: current.blocked, applied: false}}
      end
    else
      {:error, Error.new(:not_found, "пользователь не найден")}
    end
  end

  @doc "Действующие блокировки пользователя."
  @spec blocks(non_neg_integer()) :: [Block.t()]
  def blocks(user_id),
    do: Repo.all(from b in Block, where: b.user_id == ^user_id and b.blocked)

  @doc """
  Блокировки для `Synced` (Р87): с нуля — действующие; иначе — изменённые
  после версии `since`, и снятые тоже (`blocked` = false), чтобы клиент их
  убрал.
  """
  @spec blocks_since(non_neg_integer(), non_neg_integer()) :: [Block.t()]
  def blocks_since(user_id, 0), do: blocks(user_id)

  def blocks_since(user_id, since),
    do: Repo.all(from b in Block, where: b.user_id == ^user_id and b.version > ^since)

  @doc "Есть ли блокировка в любом направлении."
  def blocked_between?(a, b) do
    Repo.exists?(
      from r in Block,
        where:
          r.blocked and
            ((r.user_id == ^a and r.blocked_id == ^b) or
               (r.user_id == ^b and r.blocked_id == ^a))
    )
  end

  @doc "Есть ли блокировка с новым участником, в том числе между двумя приглашёнными."
  def blocks_group_addition?(members, invited) do
    all = members ++ invited

    Repo.exists?(
      from b in Block,
        where:
          b.blocked and
            ((b.user_id in ^invited and b.blocked_id in ^all) or
               (b.user_id in ^all and b.blocked_id in ^invited))
    )
  end

  @doc "Кому нельзя присоединиться из-за блокировки с кем-либо в звонке."
  def blocked_call_targets(_, []), do: []

  def blocked_call_targets(connected, targets) do
    Repo.all(
      from b in Block,
        where:
          b.blocked and
            ((b.user_id in ^targets and b.blocked_id in ^connected) or
               (b.blocked_id in ^targets and b.user_id in ^connected)),
        select: {b.user_id, b.blocked_id}
    )
    |> Enum.map(fn {a, b} -> if a in targets, do: a, else: b end)
  end

  @doc "Кого пользователь заблокировал."
  @spec blocked_ids(non_neg_integer()) :: [non_neg_integer()]
  def blocked_ids(user_id),
    do:
      Repo.all(from b in Block, where: b.user_id == ^user_id and b.blocked, select: b.blocked_id)

  @doc "Кто заблокировал пользователя: его карточка у них в списке блокировок."
  @spec blocker_ids(non_neg_integer()) :: [non_neg_integer()]
  def blocker_ids(user_id),
    do:
      Repo.all(from b in Block, where: b.blocked_id == ^user_id and b.blocked, select: b.user_id)
end
