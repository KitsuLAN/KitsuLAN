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
  @spec default_last_read(Kitsulan.Guilds.Member.t() | %{joined_at: DateTime.t()} | DateTime.t()) ::
          non_neg_integer()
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
    Repo.insert_all(
      ReadState,
      [
        %{
          user_id: user_id,
          channel_id: channel_id,
          guild_id: guild_id,
          last_read_message_id: message_id,
          mention_count: 0
        }
      ],
      on_conflict:
        from(r in ReadState,
          update: [
            set: [
              last_read_message_id:
                fragment("GREATEST(?, EXCLUDED.last_read_message_id)", r.last_read_message_id),
              mention_count: 0
            ]
          ]
        ),
      conflict_target: [:user_id, :channel_id]
    )
  end

  @doc """
  +1 упоминание каждому из `joined` (пользователь → участник сообщества или
  личного канала, `default_last_read/1`); строки нет — создаётся с отсчётом
  от вступления.
  """
  def add_mention!(_guild_id, joined, _channel_id) when map_size(joined) == 0, do: :ok

  def add_mention!(guild_id, joined, channel_id) do
    rows =
      for {user_id, member} <- joined do
        %{
          user_id: user_id,
          channel_id: channel_id,
          guild_id: guild_id,
          last_read_message_id: default_last_read(member),
          mention_count: 1
        }
      end

    Repo.insert_all(ReadState, rows,
      on_conflict: from(r in ReadState, update: [inc: [mention_count: 1]]),
      conflict_target: [:user_id, :channel_id]
    )

    :ok
  end

  @doc """
  Отметка прочитанного: только растёт (повтор и старый id безвредны);
  упоминания пересчитываются после новой отметки — с учётом отключённого
  участником (`filter`, Р45) и без авторов, которых он заблокировал
  (`filter.blocked`, Р49).

  Пишет процесс запроса, а не писатель канала, поэтому строка читается под
  блокировкой: два устройства не откатят отметку друг друга, а упоминание,
  которое писатель добавит между подсчётом и записью (`add_mention!`), не
  затрётся — он ждёт блокировки и прибавит после.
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
    {:ok, state} =
      Repo.transaction(fn ->
        # Строки ещё нет — та, что получилась бы при вступлении: упоминаний
        # не было, иначе `add_mention!` создал бы её сам.
        default = %{default_state(user_id, channel_id, member) | guild_id: guild_id}

        Repo.insert_all(ReadState, [Map.take(default, ReadState.__schema__(:fields))],
          on_conflict: :nothing,
          conflict_target: [:user_id, :channel_id]
        )

        current =
          Repo.one!(
            from r in ReadState,
              where: r.user_id == ^user_id and r.channel_id == ^channel_id,
              lock: "FOR UPDATE"
          )

        last_read = max(current.last_read_message_id, message_id)
        mentions = count_mentions(channel_id, user_id, member.role_ids, last_read, filter)

        current
        |> Ecto.Changeset.change(last_read_message_id: last_read, mention_count: mentions)
        |> Repo.update!()
      end)

    view(state)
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

    heads =
      Repo.all(from s in ChannelState, where: s.channel_id in ^ids)
      |> Map.new(&{&1.channel_id, &1})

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

    # Считать есть что — только там, где последнее сообщение новее отметки.
    pending =
      for c <- channels,
          {last_read, _} = marks[c.channel_id],
          head = heads[c.channel_id],
          head && head.last_message_id > last_read,
          do: {c.channel_id, last_read}

    unread = unread_counts(user_id, pending)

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

    {views, heads}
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

  # Личный канал: каждое непрочитанное сообщение собеседника — упоминание (Р51).
  defp count_mentions(channel_id, user_id, _role_ids, last_read, %{all_unread: true}),
    do: count(unread_query(channel_id, user_id, last_read))

  defp count_mentions(channel_id, user_id, role_ids, last_read, filter) do
    everyone = not filter.everyone
    role_ids = if filter.roles, do: [], else: role_ids
    blocked = Map.get(filter, :blocked, [])

    channel_id
    |> unread_query(user_id, last_read)
    |> where([m], m.author_id not in ^blocked)
    |> where(
      [m],
      (^everyone and m.mention_everyone) or
        fragment(
          "EXISTS (SELECT 1 FROM message_user_mentions u WHERE u.channel_id = ? AND u.message_id = ? AND u.user_id = ?)",
          m.channel_id,
          m.id,
          ^user_id
        ) or
        fragment(
          "EXISTS (SELECT 1 FROM message_role_mentions r WHERE r.channel_id = ? AND r.message_id = ? AND r.role_id = ANY(?))",
          m.channel_id,
          m.id,
          type(^role_ids, {:array, :integer})
        )
    )
    |> count()
  end

  defp count(query) do
    Repo.one(
      from s in subquery(query |> select([m], m.id) |> limit(@count_cap)), select: count(s.id)
    )
  end
end
