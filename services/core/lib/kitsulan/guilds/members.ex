defmodule Kitsulan.Guilds.Members do
  @moduledoc """
  Поиск участников гильдии — для `RequestMembers` (подсказки упоминаний,
  карточки по id) и страницы участников (`page/3`, Р76). Читает базу в
  вызывающем процессе: копировать состояние большой гильдии из её процесса
  незачем.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Presence, Repo, Snowflake}
  alias Kitsulan.Guilds.Member
  alias Kitsulan.Identity.User

  @default_limit 100
  @max_limit 1_000
  @max_ids 100
  @page_limit 25
  @max_page 100
  @max_query 100
  @max_roles 10
  @max_bigint 9_223_372_036_854_775_807

  @type row :: %{member: Member.t(), user: User.t(), presence: Presence.t()}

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

  @typedoc "Запрос страницы участников; границы времени — мс Unix, 0 — без границы."
  @type page_params :: %{
          query: String.t(),
          role_ids: [non_neg_integer()],
          join_sources: [atom()],
          invite_codes: [String.t()],
          sort: :joined_at | :username,
          descending: boolean(),
          offset: non_neg_integer(),
          limit: non_neg_integer(),
          joined_since_ms: non_neg_integer(),
          joined_until_ms: non_neg_integer(),
          created_since_ms: non_neg_integer(),
          created_until_ms: non_neg_integer()
        }

  @doc """
  Страница участников (Р76): отбор по имени или id, ролям (нужны все) и
  времени вступления и создания учётной записи; порядок — по вступлению или
  имени пользователя; `total` — сколько подходит всего. Права проверяет
  вызывающий (`Kitsulan.Guilds.search_members/3`).
  """
  @spec page(non_neg_integer(), page_params(), :with_sources | :without_sources) :: %{
          rows: [row()],
          total: non_neg_integer()
        }
  def page(guild_id, params, visibility) do
    role_ids =
      params.role_ids |> Enum.reject(&(&1 == guild_id)) |> Enum.uniq() |> Enum.take(@max_roles)

    filtered =
      from(m in Member, join: u in User, on: u.id == m.user_id, where: m.guild_id == ^guild_id)
      |> named(params.query |> String.trim() |> String.slice(0, @max_query))
      |> with_roles(guild_id, role_ids)
      |> with_sources(params.join_sources, params.invite_codes)
      |> joined(params.joined_since_ms, params.joined_until_ms)
      |> created(params.created_since_ms, params.created_until_ms)

    total = Repo.aggregate(filtered, :count)
    limit = if params.limit == 0, do: @page_limit, else: min(params.limit, @max_page)
    direction = if params.descending, do: :desc, else: :asc

    ordered =
      case params.sort do
        :username ->
          order_by(filtered, [m, u], [{^direction, u.username}, {^direction, u.id}])

        :joined_at ->
          order_by(filtered, [m], [{^direction, m.joined_at}, {^direction, m.user_id}])
      end

    page = ordered |> offset(^params.offset) |> limit(^limit)

    pairs =
      case visibility do
        :with_sources ->
          fields = Member.__schema__(:fields)
          Repo.all(from [m, u] in page, select: {struct(m, ^fields), u})

        _ ->
          Repo.all(from [m, u] in page, select: {m, u})
      end

    %{rows: with_member_roles(guild_id, pairs), total: total}
  end

  defp with_sources(query, sources, codes) do
    query = if sources == [], do: query, else: where(query, [m], m.join_source in ^sources)
    if codes == [], do: query, else: where(query, [m], m.source_invite_code in ^codes)
  end

  defp named(query, ""), do: query

  defp named(query, text) do
    prefix = escape_like(String.downcase(text)) <> "%"

    names =
      dynamic(
        [m, u],
        ilike(u.username, ^prefix) or ilike(u.display_name, ^prefix) or ilike(m.nickname, ^prefix)
      )

    case Integer.parse(text) do
      {id, ""} when id > 0 and id <= @max_bigint ->
        where(query, ^dynamic([m], m.user_id == ^id or ^names))

      _ ->
        where(query, ^names)
    end
  end

  defp with_roles(query, _guild_id, []), do: query

  defp with_roles(query, guild_id, role_ids) do
    having_all =
      from mr in "member_roles",
        where: mr.guild_id == ^guild_id and mr.role_id in ^role_ids,
        group_by: mr.user_id,
        having: count(mr.role_id, :distinct) == ^length(role_ids),
        select: mr.user_id

    where(query, [m], m.user_id in subquery(having_all))
  end

  defp joined(query, since, until) do
    query
    |> then(&if since > 0, do: where(&1, [m], m.joined_at >= ^at(since)), else: &1)
    |> then(&if until > 0, do: where(&1, [m], m.joined_at < ^at(until + 1)), else: &1)
  end

  # Время создания учётной записи — в её Snowflake id.
  defp created(query, since, until) do
    query
    |> then(&if since > 0, do: where(&1, [m, u], u.id >= ^first_id(since)), else: &1)
    |> then(&if until > 0, do: where(&1, [m, u], u.id < ^first_id(until + 1)), else: &1)
  end

  # Дальше суток вперёд времени нет: и Snowflake, и DateTime ограничены.
  defp clamp_ms(ms), do: min(ms, System.os_time(:millisecond) + 86_400_000)

  defp at(ms), do: DateTime.from_unix!(clamp_ms(ms), :millisecond)

  defp first_id(ms), do: Snowflake.compose(max(clamp_ms(ms), Snowflake.epoch_ms()), 0, 0)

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

    with_member_roles(guild_id, pairs)
  end

  defp with_member_roles(guild_id, pairs) do
    user_ids = Enum.map(pairs, fn {m, _} -> m.user_id end)

    roles =
      Repo.all(
        from mr in "member_roles",
          where: mr.guild_id == ^guild_id and mr.user_id in ^user_ids,
          select: {mr.user_id, mr.role_id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    timeouts = Kitsulan.Guilds.Timeouts.load(guild_id, user_ids)

    for {member, user} <- pairs do
      %{
        member: %{
          member
          | role_ids: Map.get(roles, member.user_id, []),
            timeout_until_ms: Map.get(timeouts, member.user_id, 0)
        },
        user: user,
        presence: Presence.current(user.id)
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
