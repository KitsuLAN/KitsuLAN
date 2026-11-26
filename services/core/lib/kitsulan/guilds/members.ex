defmodule Kitsulan.Guilds.Members do
  @moduledoc """
  Поиск участников гильдии — для `RequestMembers` (список участников,
  подсказки упоминаний). Читает базу в вызывающем процессе: копировать
  состояние большой гильдии из её процесса незачем.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Presence, Repo}
  alias Kitsulan.Guilds.Member
  alias Kitsulan.Identity.User

  @default_limit 100
  @max_limit 1_000
  @max_ids 100

  @type row :: %{member: Member.t(), user: User.t(), status: Presence.status()}

  @doc "Участники по началу имени пользователя, отображаемого имени или ника; пустой запрос — все. Не участнику — NOT_FOUND."
  @spec search(non_neg_integer(), non_neg_integer(), String.t(), non_neg_integer()) ::
          {:ok, [row()]} | {:error, Error.t()}
  def search(guild_id, requester, query, limit) do
    with :ok <- member(guild_id, requester) do
      {:ok, rows(guild_id, &matching(&1, String.trim(query || "")), clamp(limit))}
    end
  end

  @doc "Участники среди данных людей (не больше #{@max_ids}); кто не в гильдии — пропускается."
  @spec by_ids(non_neg_integer(), non_neg_integer(), [non_neg_integer()]) ::
          {:ok, [row()]} | {:error, Error.t()}
  def by_ids(guild_id, requester, user_ids) do
    ids = user_ids |> Enum.uniq() |> Enum.take(@max_ids)

    with :ok <- member(guild_id, requester) do
      {:ok, rows(guild_id, &where(&1, [m], m.user_id in ^ids), @max_ids)}
    end
  end

  defp member(guild_id, requester) do
    if Repo.exists?(from m in Member, where: m.guild_id == ^guild_id and m.user_id == ^requester),
      do: :ok,
      else: {:error, Error.new(:not_found, "гильдия не найдена")}
  end

  defp rows(guild_id, filter, limit) do
    pairs =
      from(m in Member,
        join: u in User,
        on: u.id == m.user_id,
        where: m.guild_id == ^guild_id,
        order_by: u.username,
        limit: ^limit,
        select: {m, u}
      )
      |> filter.()
      |> Repo.all()

    user_ids = Enum.map(pairs, fn {m, _} -> m.user_id end)

    roles =
      Repo.all(
        from mr in "member_roles",
          where: mr.guild_id == ^guild_id and mr.user_id in ^user_ids,
          select: {mr.user_id, mr.role_id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    for {member, user} <- pairs do
      %{
        member: %{member | role_ids: Map.get(roles, member.user_id, [])},
        user: user,
        status: Presence.status(user.id)
      }
    end
  end

  defp matching(query, ""), do: query

  defp matching(query, text) do
    prefix = escape_like(String.downcase(text)) <> "%"

    where(
      query,
      [m, u],
      ilike(u.username, ^prefix) or ilike(u.display_name, ^prefix) or ilike(m.nickname, ^prefix)
    )
  end

  # %, _ и \ в запросе — буквально, а не шаблоном LIKE.
  defp escape_like(text), do: String.replace(text, ~r/([\\%_])/, "\\\\\\1")

  defp clamp(0), do: @default_limit
  defp clamp(limit), do: min(limit, @max_limit)
end
