defmodule Kitsulan.Relationships.Friends do
  @moduledoc """
  Одна строка на пару. requested_by хранит отправителя до взаимного согласия.
  Снимок всегда полный, событие сообщает сессии, какую пару перечитать.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Kitsulan.{Direct, Error, Repo}
  alias Kitsulan.Identity.{User, Username}
  alias Kitsulan.Relationships.Block

  @primary_key false
  schema "friendships" do
    field :low_id, :id, primary_key: true
    field :high_id, :id, primary_key: true
    field :requested_by, :id
    field :since, :utc_datetime_usec
    field :low_nick, :string
    field :high_nick, :string
  end

  defp pair(a, b), do: [low_id: min(a, b), high_id: max(a, b)]
  defp rows(id), do: from(f in __MODULE__, where: f.low_id == ^id or f.high_id == ^id)
  defp peer(f, id), do: if(f.low_id == id, do: f.high_id, else: f.low_id)
  defp nick(a, b), do: if(a < b, do: :low_nick, else: :high_nick)

  def list(id), do: Enum.map(Repo.all(rows(id)), &view(&1, id))
  def ids(id), do: for(f <- Repo.all(rows(id)), is_nil(f.requested_by), do: peer(f, id))
  def peers(id), do: Enum.map(Repo.all(rows(id)), &peer(&1, id))
  def get(a, b), do: view(Repo.get_by(__MODULE__, pair(a, b)), a)
  def friends?(a, b), do: match?(%{state: :friend}, get(a, b))

  def mutual(a, a), do: []

  def mutual(a, b) do
    friends = MapSet.new(ids(a))
    Enum.filter(ids(b), &MapSet.member?(friends, &1))
  end

  defp view(nil, _), do: nil

  defp view(f, id) do
    other = peer(f, id)

    state =
      case f.requested_by do
        nil -> :friend
        ^id -> :outgoing
        _ -> :incoming
      end

    %{user_id: other, state: state, since: f.since, nickname: Map.fetch!(f, nick(id, other))}
  end

  # Общая с блокировкой транзакционная блокировка, в том числе когда строки ещё нет.
  def lock!(a, b) when is_integer(a) and is_integer(b) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "friend:#{min(a, b)}:#{max(a, b)}"
    ])
  end

  def remove!(a, b) do
    {count, _} = Repo.delete_all(from f in __MODULE__, where: ^pair(a, b))
    count > 0
  end

  def change(actor, {:username, name}, {:request, true} = action) do
    case Repo.get_by(User, username: Username.normalize(name)) do
      nil -> missing()
      user -> change(actor, {:user_id, user.id}, action)
    end
  end

  def change(actor, {:user_id, actor}, _),
    do: {:error, Error.invalid("user_id", "нельзя добавить себя")}

  def change(actor, {:user_id, target}, action)
      when target > 0 and target <= 9_223_372_036_854_775_807 do
    result =
      Repo.transaction(fn ->
        lock!(actor, target)
        row = Repo.get_by(__MODULE__, pair(actor, target))

        case apply_change(row, actor, target, action) do
          {:error, error} -> Repo.rollback(error)
          scope -> scope
        end
      end)

    case result do
      {:ok, :both} ->
        announce(actor, target)
        announce(target, actor)
        recheck(actor, target)

      {:ok, :self} ->
        announce(actor, target)

      {:ok, :unchanged} ->
        :ok

      error ->
        error
    end
  end

  def change(_, _, _), do: {:error, Error.invalid("target", "укажите пользователя")}

  # Биты FriendSourceFlags. Уже отправленная встречная заявка сама выражает согласие.
  defp accepts_request?(a, b) do
    {flags, _} = Map.get(Kitsulan.Settings.user_settings(b).fields, :friend_source_flags, {3, 0})

    Bitwise.band(flags, 4) != 0 or
      (Bitwise.band(flags, 2) != 0 and Direct.shared_guild?(a, b)) or
      (Bitwise.band(flags, 1) != 0 and mutual(a, b) != [])
  end

  defp apply_change(nil, a, b, {:request, true}) do
    if available?(a, b) and accepts_request?(a, b) do
      Repo.insert!(
        struct!(__MODULE__, pair(a, b) ++ [requested_by: a, since: DateTime.utc_now()])
      )

      :both
    else
      missing()
    end
  end

  defp apply_change(%{requested_by: b} = row, a, b, {action, true})
       when action in [:accept, :request] do
    if available?(a, b) do
      Repo.update!(Ecto.Changeset.change(row, requested_by: nil, since: DateTime.utc_now()))
      :both
    else
      missing()
    end
  end

  defp apply_change(%{requested_by: nil}, _, _, {action, true})
       when action in [:request, :accept], do: :unchanged

  defp apply_change(%{requested_by: a}, a, _, {:request, true}), do: :unchanged
  defp apply_change(_, _, _, {:accept, true}), do: missing()
  defp apply_change(_, a, b, {:remove, true}), do: if(remove!(a, b), do: :both, else: :unchanged)

  defp apply_change(%{requested_by: nil} = row, a, b, {:nickname, name}) do
    name = String.trim(name)

    if length(String.codepoints(name)) <= 32 and not String.match?(name, ~r/\p{Cc}/u) do
      Repo.update!(Ecto.Changeset.change(row, [{nick(a, b), if(name != "", do: name)}]))
      :self
    else
      {:error, Error.invalid("nickname", "не более 32 символов без управляющих знаков")}
    end
  end

  defp apply_change(_, _, _, {:nickname, _}), do: missing()
  defp apply_change(_, _, _, _), do: {:error, Error.invalid("action", "укажите действие")}

  defp available?(a, b) do
    users =
      Repo.all(
        from u in User,
          where: u.id in ^[a, b] and is_nil(u.deleted_at) and is_nil(u.deactivated_at),
          order_by: u.id,
          lock: "FOR SHARE",
          select: u.id
      )

    length(users) == 2 and
      not Repo.exists?(
        from r in Block,
          where:
            r.blocked and
              ((r.user_id == ^a and r.blocked_id == ^b) or
                 (r.user_id == ^b and r.blocked_id == ^a))
      )
  end

  defp missing, do: {:error, Error.new(:not_found, "заявка недоступна")}

  def announce(user, peer),
    do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user}", {:friend_changed, peer})

  defp recheck(a, b) do
    if channel = Direct.channel_between(a, b), do: Direct.Server.recheck(channel)
    :ok
  end
end
