defmodule Kitsulan.Messages.ReadStates do
  @moduledoc """
  Прочитанное и упоминания. Непрочитанное считает сервер (Р19): удаления и
  права клиент сам честно не учтёт.

  Пока пользователь ничего не отметил в канале, строки нет, а отсчёт идёт
  от его вступления в гильдию — Snowflake того момента. Поэтому строки при
  вступлении не создаются, а старое не считается непрочитанным.
  """

  import Ecto.Query

  alias Kitsulan.{Repo, Snowflake}
  alias Kitsulan.Messages.{ChannelState, Message, ReadState}

  # Дальше клиент показывает «999+».
  @count_cap 1_000

  @type view :: %{
          channel_id: non_neg_integer(),
          last_read_message_id: non_neg_integer(),
          unread_count: non_neg_integer(),
          mention_count: non_neg_integer()
        }

  @doc """
  Отсчёт по умолчанию: всё, что создано начиная с миллисекунды вступления, —
  непрочитанное. Поэтому на единицу меньше `compose(ms, 0, 0)`: первое
  сообщение той же миллисекунды (узел 0, счётчик 0) имеет ровно этот id.
  Участник сообщества — от рубежа вступления (`joined_id`,
  `Snowflake.fence/0`, Р313): id сообщений могут опережать часы. Личный
  канал — от времени: до открытия в нём сообщений нет.
  """
  @spec default_last_read(
          Kitsulan.Direct.State.group_member()
          | Kitsulan.Guilds.Member.t()
          | %{joined_at: DateTime.t()}
          | DateTime.t()
        ) ::
          non_neg_integer()
  def default_last_read(%{history_floor: first}), do: max(0, first - 1)
  def default_last_read(%Kitsulan.Guilds.Member{joined_id: joined_id}), do: joined_id - 1
  def default_last_read(%{joined_at: %DateTime{} = joined_at}), do: default_last_read(joined_at)

  def default_last_read(%DateTime{} = joined_at) do
    ms = max(DateTime.to_unix(joined_at, :millisecond), Snowflake.epoch_ms() + 1)
    Snowflake.compose(ms, 0, 0) - 1
  end

  @doc """
  Отправил сообщение — значит, прочитал всё до него. `guild_id` — сообщество
  канала (nil — личный): по нему выход уносит строку каскадом.
  """
  def mark_read!(guild_id, user_id, channel_id, message_id) do
    # Функцией базы `mark_read`: прочитанное пишет только она и функции потока (Р314).
    Repo.query!("SELECT mark_read($1, $2, $3, $4)", [user_id, guild_id, channel_id, message_id])
    :ok
  end

  @doc """
  Отметка прочитанного: только растёт (повтор и старый id безвредны);
  упоминания пересчитываются после новой отметки — с учётом отключённого
  участником (`filter`, Р45) и без авторов, которых он заблокировал
  (`filter.blocked`, Р49).

  Один вызов функции базы `ack_read` (Р311, шаг 4): строка заблокирована
  только на время вызова — два устройства не откатят отметку друг друга, а
  упоминание, которое отправка добавит в тот же миг, не затрётся: она ждёт
  микросекунды и прибавит после. Ответ — вид с отметкой, непрочитанным и
  упоминаниями.
  """
  @spec ack!(
          non_neg_integer() | nil,
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          map(),
          map()
        ) :: view()
  def ack!(guild_id, user_id, channel_id, message_id, member, filter) do
    all_unread = Map.get(filter, :all_unread, false)

    %{rows: [[last_read, unread, mentions]]} =
      Repo.query!("SELECT * FROM ack_read($1, $2, $3, $4, $5, $6, $7, $8, $9)", [
        user_id,
        guild_id,
        channel_id,
        message_id,
        default_last_read(member),
        all_unread,
        not all_unread and not filter.everyone,
        if(all_unread or filter.roles, do: [], else: member.role_ids),
        @count_cap
      ])

    %{
      channel_id: channel_id,
      last_read_message_id: last_read,
      unread_count: unread,
      mention_count: mentions
    }
  end

  @typedoc """
  Готовое прочитанное для события (`read_states_changed`): отметка и упоминания из записи;
  непрочитанное — если известно (автор сообщения, отметка с этого же устройства), иначе `nil` — его
  досчитывает сессия получателя (`unread_count/3`).
  """
  @type mark :: %{
          last_read: non_neg_integer(),
          mention_count: non_neg_integer(),
          unread: non_neg_integer() | nil
        }

  @doc "Готовое прочитанное автора сообщения: прочитано всё до его сообщения включительно."
  @spec read_up_to(non_neg_integer()) :: mark()
  def read_up_to(message_id), do: %{last_read: message_id, mention_count: 0, unread: 0}

  @doc "Непрочитанное человека в канале после отметки — функцией базы `unread_count`."
  @spec unread_count(non_neg_integer(), non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def unread_count(user_id, channel_id, last_read) do
    %{rows: [[count]]} =
      Repo.query!("SELECT unread_count($1, $2, $3, $4)", [
        user_id,
        channel_id,
        last_read,
        @count_cap
      ])

    count
  end

  @doc "Сохранённая позиция для уже авторизованной страницы истории, без создания отметки."
  def cursor(user_id, channel_id) do
    Repo.one(
      from r in ReadState,
        where: r.user_id == ^user_id and r.channel_id == ^channel_id,
        select: r.last_read_message_id
    ) || 0
  end

  @doc "Прочитанное в канале; строки нет — отсчёт от вступления."
  @spec get(non_neg_integer(), non_neg_integer(), map()) :: ReadState.t()
  def get(user_id, channel_id, member) do
    Repo.get_by(ReadState, user_id: user_id, channel_id: channel_id) ||
      default_state(user_id, channel_id, member)
  end

  defp default_state(user_id, channel_id, member) do
    %ReadState{
      user_id: user_id,
      channel_id: channel_id,
      last_read_message_id: default_last_read(member),
      mention_count: 0
    }
  end

  @typedoc "Канал для пакетного вида: сообщество (0 — личный) и отсчёт по умолчанию."
  @type channel :: %{
          channel_id: non_neg_integer(),
          guild_id: non_neg_integer(),
          default_last_read: non_neg_integer()
        }

  @doc "Головы каналов по id (`ChannelState`; нет строки — нет ключа): `Synced` и `ChannelHeads` (Р367)."
  @spec heads([non_neg_integer()]) :: %{non_neg_integer() => ChannelState.t()}
  def heads([]), do: %{}

  def heads(ids) do
    Repo.all(from s in ChannelState, where: s.channel_id in ^ids)
    |> Map.new(&{&1.channel_id, &1})
  end

  @doc """
  Прочитанное и непрочитанное многих каналов разом — для `Synced`: головы
  каналов, строки прочитанного и подсчёт — по запросу на всё, а не по два на
  канал. Канал, где после отметки ничего нет, не считается вовсе.
  Возвращает `{виды, головы}`; голова — `ChannelState` (pts, последнее).
  """
  @spec views(non_neg_integer(), [channel()]) ::
          {[map()], %{non_neg_integer() => ChannelState.t()}}
  def views(_user_id, []), do: {[], %{}}

  def views(user_id, channels) do
    ids = Enum.map(channels, & &1.channel_id)
    heads = heads(ids)

    rows =
      Repo.all(from r in ReadState, where: r.user_id == ^user_id and r.channel_id in ^ids)
      |> Map.new(&{&1.channel_id, &1})

    marks =
      Map.new(channels, fn c ->
        case rows[c.channel_id] do
          nil -> {c.channel_id, {c.default_last_read, 0}}
          row -> {c.channel_id, {row.last_read_message_id, row.mention_count}}
        end
      end)

    # У форума последнее «сообщение» — id последнего поста, а не ответа.
    # Собственного потока сообщений у него нет.
    {forums, streams} = Enum.split_with(channels, &Map.get(&1, :forum, false))
    {forum_heads, counts} = forum_heads(user_id, forums, marks)

    # Считать есть что — только там, где последнее сообщение новее отметки.
    pending =
      for c <- streams,
          {last_read, _} = marks[c.channel_id],
          head = heads[c.channel_id],
          head && head.last_message_id > last_read,
          do: {c.channel_id, last_read}

    unread = Map.merge(counts, unread_counts(user_id, pending))

    views =
      for c <- channels do
        {last_read, mentions} = marks[c.channel_id]

        %{
          guild_id: c.guild_id,
          channel_id: c.channel_id,
          last_read_message_id: last_read,
          unread_count: Map.get(unread, c.channel_id, 0),
          mention_count: mentions
        }
      end

    {views, Map.merge(heads, forum_heads)}
  end

  defp forum_heads(_, [], _), do: {%{}, %{}}

  defp forum_heads(user_id, forums, marks) do
    ids = Enum.map(forums, & &1.channel_id)
    acks = Enum.map(ids, &elem(marks[&1], 0))

    %{rows: rows} =
      Repo.query!(
        """
        SELECT c.id, coalesce(max(t.id), 0),
               least(count(*) FILTER (WHERE t.id > c.ack AND t.owner_id IS DISTINCT FROM $1), $4)
        FROM unnest($2::bigint[], $3::bigint[]) AS c(id, ack)
        LEFT JOIN threads t ON t.parent_id = c.id AND t.deleted_at IS NULL AND t.kind = 1
        GROUP BY c.id
        """,
        [user_id, ids, acks, @count_cap]
      )

    heads =
      Map.new(rows, fn [id, last, _] ->
        {id, %ChannelState{channel_id: id, last_message_id: last}}
      end)

    {heads, Map.new(rows, fn [id, _, count] -> {id, count} end)}
  end

  @doc "Ответы после отметки. У ещё не открытого поста есть только метка нового поста."
  def forum_unreads(user_id, parent_id, cursors) do
    {ids, acks} = Enum.unzip(cursors)

    %{rows: rows} =
      Repo.query!(
        """
        SELECT t.id, (
          SELECT count(*) FROM (
            SELECT 1 FROM messages m
            WHERE m.channel_id = t.id AND m.id > t.id
              AND m.id > greatest(c.ack, r.last_read_message_id)
              AND (c.ack > 0 OR r.last_read_message_id IS NOT NULL)
              AND m.author_id IS DISTINCT FROM $1
            LIMIT 25
          ) replies
        )
        FROM unnest($2::bigint[], $3::bigint[]) AS c(id, ack)
        JOIN threads t ON t.id = c.id AND t.parent_id = $4 AND t.kind = 1 AND t.deleted_at IS NULL
        LEFT JOIN read_states r ON r.channel_id = t.id AND r.user_id = $1
        """,
        [user_id, ids, acks, parent_id]
      )

    Map.new(rows, fn [id, count] -> {id, count} end)
  end

  # Непрочитанное многих каналов одним запросом: по каналу — сообщения после
  # отметки, кроме своих, не больше #{@count_cap}.
  defp unread_counts(_user_id, []), do: %{}

  defp unread_counts(user_id, pending) do
    {ids, marks} = Enum.unzip(pending)

    %{rows: rows} =
      Repo.query!(
        """
        SELECT c.id, (
          SELECT count(*) FROM (
            SELECT 1 FROM messages m
            WHERE m.channel_id = c.id AND m.id > c.last_read
              AND (m.author_id IS NULL OR m.author_id <> $1)
            LIMIT $4
          ) page
        )
        FROM unnest($2::bigint[], $3::bigint[]) AS c(id, last_read)
        """,
        [user_id, ids, marks, @count_cap]
      )

    Map.new(rows, fn [id, count] -> {id, count} end)
  end

  @doc "Вид для клиента: с непрочитанным, посчитанным на сервере."
  @spec view(ReadState.t()) :: view()
  def view(%ReadState{} = state) do
    %{
      channel_id: state.channel_id,
      last_read_message_id: state.last_read_message_id,
      unread_count:
        count(unread_query(state.channel_id, state.user_id, state.last_read_message_id)),
      mention_count: state.mention_count
    }
  end

  defp unread_query(channel_id, user_id, last_read) do
    from m in Message,
      where: m.channel_id == ^channel_id and m.id > ^last_read,
      where: is_nil(m.author_id) or m.author_id != ^user_id
  end

  defp count(query) do
    Repo.one(
      from s in subquery(query |> select([m], m.id) |> limit(@count_cap)), select: count(s.id)
    )
  end
end
