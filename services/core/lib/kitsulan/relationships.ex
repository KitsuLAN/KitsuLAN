defmodule Kitsulan.Relationships do
  @moduledoc """
  Отношения между пользователями инстанса (relationship.v1). Пока — только
  блокировка (Р25). Её видит только тот, кто блокирует: заблокированный не
  получает событий, а отказ в личном канале для него неотличим от «нет общей
  гильдии».

  Блокировка — офлайн-действие по времени (Р23). Писателей несколько
  (устройства пользователя), поэтому время сравнивает сама база одним
  условным запросом.
  """

  import Ecto.Query

  alias Kitsulan.{Account, Error, OfflineAction, Repo}
  alias Kitsulan.Identity.User
  alias Kitsulan.Relationships.Block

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
            {1, _} -> {:ok, :applied}
            {0, _} -> {:error, :stale}
          end
        end)

      current = Repo.get_by!(Block, user_id: user_id, blocked_id: target_id)

      # Только устройствам того, кто блокирует; версия — следом.
      case result do
        {:ok, :applied, version} ->
          Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user_id}", {:block_changed, current})
          Account.announce(user_id, version)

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

  @doc "Кто из `user_ids` заблокировал `author` — им его упоминания не в счёт (Р49)."
  @spec blockers_of(non_neg_integer(), [non_neg_integer()]) :: [non_neg_integer()]
  def blockers_of(_author, []), do: []

  def blockers_of(author, user_ids) do
    Repo.all(
      from b in Block,
        where: b.blocked_id == ^author and b.blocked and b.user_id in ^user_ids,
        select: b.user_id
    )
  end

  @doc "Заблокировал ли кто-то из двоих другого."
  @spec blocked_between?(non_neg_integer(), non_neg_integer()) :: boolean()
  def blocked_between?(a, b) do
    Repo.exists?(
      from x in Block,
        where: x.blocked,
        where:
          (x.user_id == ^a and x.blocked_id == ^b) or (x.user_id == ^b and x.blocked_id == ^a)
    )
  end
end
