defmodule Kitsulan.Messages.Store do
  @moduledoc """
  Хранение сообщений канала — общее для гильдий и личных каналов: строка
  сообщения, `pts` и журнал изменений (Р19), версии правок (Р42, Р48),
  проверка текста, ответы и люди пачки (Р20), реакции и закрепы
  с их пределами (Р75).

  Права и рассылка — у писателя канала: процесса гильдии
  (`Kitsulan.Messages.Commands`) или процесса личного канала
  (`Kitsulan.Direct.Commands`). Отправка — один вызов функции базы
  (`send!/3`, Р311 шаг 4); `update!/4` и `delete!/2` вызываются внутри
  транзакции писателя; реакции и закрепы открывают свою.
  Писатель у канала один, поэтому пределы проверяются без гонок.

  Реакция и закреп — изменение сообщения: `pts` +1 и `:upsert` в журнале,
  так что догонка приносит сообщение целиком с новой сводкой.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Repo, Snowflake}
  alias Kitsulan.Guilds.Emojis
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.{Change, ChannelState, Embeds, Emoji, Message, Reaction, Revision}

  @max_content 4_000
  @max_delete 100
  # Р48: дальше старые версии вытесняются.
  @max_revisions 100
  # Р75: разных эмодзи на сообщение и закреплённых на канал.
  @max_reactions 20
  @max_pins 50

  def max_delete, do: @max_delete
  def max_reactions, do: @max_reactions
  def max_pins, do: @max_pins

  # --- Проверки ---

  @doc """
  Текст сообщения автора `author_id`: обрезан, не пуст (с вложениями и стикерами — может), не длиннее
  предела. Свои эмодзи (Р292) — те, что автор может ставить (Р61), чужие и удалённые — `:name:`.
  """
  @spec check_content(String.t() | nil, non_neg_integer(), boolean()) ::
          {:ok, String.t()} | {:error, Error.t()}
  def check_content(content, author_id, payload? \\ false) do
    content = String.trim(content || "")

    cond do
      # Со вложениями (Ш6а) и стикерами (Р292) текст не обязателен.
      content == "" and not payload? ->
        {:error, Error.invalid("content", "пустое сообщение")}

      String.length(content) > @max_content ->
        {:error, Error.new(:limit_exceeded, "сообщение длиннее #{@max_content} символов")}

      true ->
        {:ok, Emojis.own_content(content, author_id)}
    end
  end

  def fetch(channel_id, message_id) do
    case Repo.get_by(Message, channel_id: channel_id, id: message_id) do
      %Message{} = message -> {:ok, message}
      nil -> {:error, Error.new(:not_found, "сообщение не найдено")}
    end
  end

  @doc "Сообщения канала среди `ids` — для удаления."
  def found(channel_id, ids),
    do: Repo.all(from m in Message, where: m.channel_id == ^channel_id and m.id in ^ids)

  # --- Изменения ---

  @doc """
  Новое сообщение — один вызов функции базы `send_message` (Р311, шаг 4): ответ — есть ли такое
  сообщение в канале; id и `pts` от головы потока — id узла или, если узел отстал от канала, id
  запасного генератора базы (Р313), и тогда узел подтягивается за ним; строка, упоминания, вложения
  строками с признаками поиска, журнал, прочитанное автора и +1 упоминание оповещённым `joined`
  (пользователь → участник сообщества или личного канала: отсчёт для новой строки —
  `ReadStates.default_last_read/1`), кроме заблокировавших автора (Р49).

  `fields` — поля `Message` без id; `reply_to_id` — как прислал клиент (0 — не ответ). `guild_id` —
  сообщество канала (nil — личный): квоты больших файлов и прочитанное. Ответ — сообщение, `pts`,
  превью ответа (как у `replies/1`) и кому упоминание засчитано.
  """
  @spec send!(map(), non_neg_integer() | nil, %{non_neg_integer() => struct()}) :: %{
          message: Message.t(),
          pts: pos_integer(),
          replies: %{non_neg_integer() => Message.t()},
          notified: [non_neg_integer()]
        }
  def send!(%{channel_id: channel_id, author_id: author_id} = fields, guild_id, joined \\ %{}) do
    message = struct(Message, fields)
    candidate = Snowflake.next_id()
    {:ok, nonce} = Ecto.Type.dump(Kitsulan.UInt64, message.nonce)
    {:ok, kind} = Ecto.Type.dump(Message.__schema__(:type, :kind), message.kind)

    {notified, reads} =
      joined
      |> Enum.map(fn {user_id, member} ->
        {user_id, Kitsulan.Messages.ReadStates.default_last_read(member)}
      end)
      |> Enum.unzip()

    %{rows: [[id, pts, at, reply_id, reply_author, reply_content, reply_file, counted]]} =
      Repo.query!(
        "SELECT * FROM send_message($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17)",
        [
          channel_id,
          guild_id,
          author_id,
          candidate,
          message.content,
          nonce,
          message.reply_to_id || 0,
          message.mention_user_ids,
          message.mention_role_ids,
          message.mention_everyone,
          message.attachments,
          message.stickers,
          kind,
          message.release,
          message.call_participant_ids,
          notified,
          reads
        ]
      )

    if id != candidate, do: Snowflake.advance_past(id)

    replies =
      if reply_id,
        do: %{
          reply_id => %Message{
            channel_id: channel_id,
            id: reply_id,
            author_id: reply_author,
            content: reply_content,
            has_file: reply_file
          }
        },
        else: %{}

    %{
      message: %{
        message
        | id: id,
          created_pts: pts,
          inserted_at: at,
          reply_to_id: reply_id,
          has_file: message.attachments != []
      },
      pts: pts,
      replies: replies,
      notified: counted
    }
  end

  @doc """
  Правка: прежний текст — в версии (если текст изменился), строка, `pts`,
  журнал. `changes` — прочие поля, например упоминания. Превью ссылок, которых
  в новом тексте нет, уходят — ссылки на их картинки снимаются (Ш6в).
  """
  @spec update!(Message.t(), String.t(), integer(), keyword()) :: {Message.t(), pos_integer()}
  def update!(%Message{} = message, content, issued_at_ms, changes \\ []) do
    if content != message.content, do: keep_revision!(message)
    embeds = Embeds.kept(message.embeds, content)
    Kitsulan.Files.release!(Embeds.files(message.embeds -- embeds))

    # Упоминания — строками (Р311), не полями строки сообщения.
    {mentions, changes} = Keyword.split(changes, [:mention_user_ids, :mention_role_ids])

    updated =
      message
      |> Ecto.Changeset.change(
        [
          content: content,
          edited_at: DateTime.utc_now(),
          edit_issued_at: Kitsulan.Time.from_ms(issued_at_ms),
          embeds: embeds
        ] ++ changes
      )
      |> Repo.update!()

    updated =
      if mentions == [] do
        updated
      else
        users = Keyword.get(mentions, :mention_user_ids, message.mention_user_ids)
        roles = Keyword.get(mentions, :mention_role_ids, message.mention_role_ids)

        if {users, roles} != {message.mention_user_ids, message.mention_role_ids} do
          Repo.delete_all(mention_rows("message_user_mentions", message))
          Repo.delete_all(mention_rows("message_role_mentions", message))
          put_mentions!(message, users, roles)
        end

        %{updated | mention_user_ids: users, mention_role_ids: roles}
      end

    pts = bump_pts(message.channel_id, nil)
    record_change(message.channel_id, pts, :upsert, [updated.id])
    {updated, pts}
  end

  @doc """
  Превью ссылок сообщения (Ш6в) — без отметки правки: `pts` и `:upsert` в журнале.
  Ссылки на картинки снимает вызывающий.
  """
  @spec set_embeds!(Message.t(), [map()], boolean()) :: {Message.t(), pos_integer()}
  def set_embeds!(%Message{} = message, embeds, suppressed) do
    updated =
      message
      |> Ecto.Changeset.change(embeds: embeds, embeds_suppressed: suppressed)
      |> Repo.update!()

    {updated, touch!(message)}
  end

  @doc """
  Сведения о вложениях сообщения (закреп на узле, Ш6г; спойлер и описание, Р290) — без отметки
  правки: `pts` и `:upsert` в журнале.
  """
  @spec set_attachments!(Message.t(), [map()]) :: {Message.t(), pos_integer()}
  def set_attachments!(%Message{} = message, attachments) do
    changed =
      Enum.zip([message.attachments, attachments, Stream.iterate(0, &(&1 + 1))])

    # Меняются только сведения о файле; сам файл и порядок — нет.
    for {old, new, position} <- changed, old != new do
      Repo.update_all(
        from(a in "message_attachments",
          where: a.channel_id == ^message.channel_id and a.message_id == ^message.id,
          where: a.position == ^position
        ),
        set: [
          spoiler: new["spoiler"] == true,
          description: new["description"] || "",
          pinned: new["pinned"] == true,
          held_until: held_until(new)
        ]
      )
    end

    {%{message | attachments: attachments}, touch!(message)}
  end

  @doc """
  Звонок в сообщении-звонке (Р284) — кто побывал в голосе и когда кончился, без отметки правки:
  `pts` и `:upsert` в журнале.
  """
  @spec set_call!(Message.t(), [non_neg_integer()], DateTime.t() | nil) ::
          {Message.t(), pos_integer()}
  def set_call!(%Message{kind: :call} = message, participant_ids, ended_at) do
    updated =
      message
      |> Ecto.Changeset.change(call_participant_ids: participant_ids, call_ended_at: ended_at)
      |> Repo.update!()

    {updated, touch!(message)}
  end

  @doc """
  Версия релиза в сообщении-версии (Р307) — сменена следующей или снята с публикации, без отметки
  правки: `pts` и `:upsert` в журнале.
  """
  @spec set_release!(Message.t(), map()) :: {Message.t(), pos_integer()}
  def set_release!(%Message{kind: :release} = message, release) do
    updated = message |> Ecto.Changeset.change(release: release) |> Repo.update!()
    {updated, touch!(message)}
  end

  @doc "Сообщения-версии релиза `name` в канале (Р307), старые первыми."
  @spec releases(non_neg_integer(), String.t()) :: [Message.t()]
  def releases(channel_id, name) do
    Repo.all(
      from m in Message,
        where: m.channel_id == ^channel_id and m.kind == :release,
        where: fragment("?->>'name' = ?", m.release, ^name),
        order_by: m.id
    )
  end

  @doc "Файлы сообщения в Kitsunebi: вложения и картинки превью — их ссылки снимаются с ним."
  @spec files(%{attachments: [map()], embeds: [map()]}) :: [map()]
  def files(%{attachments: attachments, embeds: embeds}), do: attachments ++ Embeds.files(embeds)

  @doc "Удаление пачки: строки (версии — каскадом), последнее сообщение, `pts`, надгробие."
  @spec delete!(non_neg_integer(), [non_neg_integer()]) :: pos_integer()
  def delete!(channel_id, ids) do
    # Вложения, упоминания, реакции — каскадом.
    Repo.delete_all(from m in Message, where: m.channel_id == ^channel_id and m.id in ^ids)

    last =
      Repo.one(from m in Message, where: m.channel_id == ^channel_id, select: max(m.id)) || 0

    pts = bump_pts(channel_id, {:set, last})
    record_change(channel_id, pts, :delete, ids)
    pts
  end

  # --- Реакции и закрепы (Р75) ---

  @typedoc "Изменение для события: `:unchanged` — повтор, событий и `pts` нет."
  @type change :: :unchanged | {:changed, map()}

  @doc """
  Поставить реакцию `user_id`. Уже стоит — `:unchanged`; новый эмодзи сверх
  #{@max_reactions} разных — `LIMIT_EXCEEDED`. Права проверил писатель.
  """
  @spec add_reaction(non_neg_integer(), non_neg_integer(), non_neg_integer(), String.t()) ::
          {:ok, change()} | {:error, Error.t()}
  def add_reaction(channel_id, message_id, user_id, emoji) do
    with {:ok, emoji} <- reaction_emoji(emoji, user_id),
         {:ok, message} <- fetch(channel_id, message_id) do
      emoji = same_key(message, emoji)

      cond do
        reacted?(message, user_id, emoji) ->
          {:ok, :unchanged}

        emoji not in message.reaction_emojis and
            length(message.reaction_emojis) >= @max_reactions ->
          {:error, Error.new(:limit_exceeded, "у сообщения уже #{@max_reactions} разных реакций")}

        true ->
          {:ok, change} = Repo.transaction(fn -> react!(message, user_id, emoji, 1) end)
          {:ok, {:changed, change}}
      end
    end
  end

  @doc "Снять реакцию `user_id`. Её нет — `:unchanged`. Права проверил писатель."
  @spec remove_reaction(non_neg_integer(), non_neg_integer(), non_neg_integer(), String.t()) ::
          {:ok, change()} | {:error, Error.t()}
  def remove_reaction(channel_id, message_id, user_id, emoji) do
    with {:ok, emoji} <- removable_emoji(emoji),
         {:ok, message} <- fetch(channel_id, message_id) do
      emoji = same_key(message, emoji)

      if reacted?(message, user_id, emoji) do
        {:ok, change} = Repo.transaction(fn -> react!(message, user_id, emoji, -1) end)
        {:ok, {:changed, change}}
      else
        {:ok, :unchanged}
      end
    end
  end

  @doc """
  Снять все реакции сообщения (`emoji` — `nil`) или все одним эмодзи (Р294). Снимать нечего —
  `:unchanged`. Права проверил писатель.
  """
  @spec clear_reactions(non_neg_integer(), non_neg_integer(), String.t() | nil) ::
          {:ok, change()} | {:error, Error.t()}
  def clear_reactions(channel_id, message_id, emoji) do
    with {:ok, emoji} <- clearable_emoji(emoji),
         {:ok, message} <- fetch(channel_id, message_id) do
      key = emoji && same_key(message, emoji)

      if (key == nil and message.reaction_emojis == []) or
           (key != nil and key not in message.reaction_emojis) do
        {:ok, :unchanged}
      else
        {:ok, change} = Repo.transaction(fn -> clear!(message, key) end)
        {:ok, {:changed, change}}
      end
    end
  end

  @doc """
  Кто поставил реакцию `emoji` (Р294): по возрастанию id, после `after_id`, не больше `limit`; второе —
  есть ли ещё. Свой эмодзи — по id, под каким бы именем он ни стоял. Права проверил вызывающий.
  """
  @spec reaction_users(
          non_neg_integer(),
          non_neg_integer(),
          String.t(),
          non_neg_integer(),
          pos_integer()
        ) :: {:ok, [User.t()], boolean()} | {:error, Error.t()}
  def reaction_users(channel_id, message_id, emoji, after_id, limit) do
    with {:ok, emoji} <- removable_emoji(emoji),
         {:ok, message} <- fetch(channel_id, message_id) do
      key = same_key(message, emoji)

      users =
        Repo.all(
          from r in Reaction,
            join: u in User,
            on: u.id == r.user_id,
            where: r.channel_id == ^channel_id and r.message_id == ^message_id,
            where: r.emoji == ^key and r.user_id > ^after_id,
            order_by: r.user_id,
            limit: ^(limit + 1),
            select: u
        )

      {:ok, Enum.take(users, limit), length(users) > limit}
    end
  end

  # Эмодзи реакции: Unicode (Р75) или свой эмодзи сообщества, которое человек может ставить (Р292).
  defp reaction_emoji(emoji, user_id) do
    case Emojis.reaction_key(emoji, user_id) do
      :not_custom -> Emoji.check(emoji)
      result -> result
    end
  end

  # Снять можно и свой эмодзи сообщества, из которого вышел, и удалённый: по id.
  defp removable_emoji(emoji) do
    case Emojis.custom_id(emoji) do
      {:ok, _id} -> {:ok, emoji}
      :not_custom -> Emoji.check(emoji)
    end
  end

  defp clearable_emoji(nil), do: {:ok, nil}
  defp clearable_emoji(emoji), do: removable_emoji(emoji)

  # Свой эмодзи — одна реакция на id: если он уже стоит у сообщения под прежним именем — тот ключ.
  defp same_key(message, emoji) do
    case Emojis.custom_id(emoji) do
      {:ok, id} -> Enum.find(message.reaction_emojis, emoji, &(Emojis.custom_id(&1) == {:ok, id}))
      :not_custom -> emoji
    end
  end

  @doc "Закрепить. Уже закреплено — `:unchanged`; сверх #{@max_pins} в канале — `LIMIT_EXCEEDED`."
  @spec pin(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, change()} | {:error, Error.t()}
  def pin(channel_id, message_id, user_id) do
    with {:ok, message} <- fetch(channel_id, message_id) do
      cond do
        message.pinned_at != nil ->
          {:ok, :unchanged}

        pinned_count(channel_id) >= @max_pins ->
          {:error, Error.new(:limit_exceeded, "в канале уже #{@max_pins} закреплённых")}

        true ->
          {:ok, change} =
            Repo.transaction(fn -> set_pin!(message, user_id, DateTime.utc_now()) end)

          {:ok, {:changed, change}}
      end
    end
  end

  @doc "Открепить. Не закреплено — `:unchanged`."
  @spec unpin(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, change()} | {:error, Error.t()}
  def unpin(channel_id, message_id, user_id) do
    with {:ok, message} <- fetch(channel_id, message_id) do
      if message.pinned_at do
        {:ok, change} = Repo.transaction(fn -> set_pin!(message, user_id, nil) end)
        {:ok, {:changed, change}}
      else
        {:ok, :unchanged}
      end
    end
  end

  @doc "Закреплённые канала: сначала закреплённые последними."
  def pinned(channel_id) do
    Repo.all(
      from m in Message,
        where: m.channel_id == ^channel_id and not is_nil(m.pinned_at),
        order_by: [desc: m.pinned_at, desc: m.id]
    )
  end

  @doc "Сообщения глазами читателя: его реакции — для `Reaction.me`."
  @spec with_reactions([Message.t()], non_neg_integer()) :: [Message.t()]
  def with_reactions(messages, viewer) do
    case for(m <- messages, m.reaction_emojis != [], do: m) do
      [] ->
        messages

      [%Message{channel_id: channel_id} | _] = reacted ->
        ids = Enum.map(reacted, & &1.id)

        mine =
          Repo.all(
            from r in Reaction,
              where: r.channel_id == ^channel_id and r.message_id in ^ids,
              where: r.user_id == ^viewer,
              select: {r.message_id, r.emoji}
          )
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

        Enum.map(messages, &%{&1 | reacted: %{viewer => Map.get(mine, &1.id, [])}})
    end
  end

  @doc """
  Сообщение для рассылки: реакции всех, кто их поставил. Рассылка оставляет
  каждой сессии только её (`Message.for_viewer/2`).
  """
  @spec with_reactors(Message.t()) :: Message.t()
  def with_reactors(%Message{reaction_emojis: []} = message), do: message

  def with_reactors(%Message{} = message) do
    reacted =
      Repo.all(
        from r in Reaction,
          where: r.channel_id == ^message.channel_id and r.message_id == ^message.id,
          select: {r.user_id, r.emoji}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    %{message | reacted: reacted}
  end

  # --- Люди пачки (Р20) ---

  @doc """
  Сообщения, на которые отвечают сообщения пачки: id → сообщение. Ответ —
  только в своём канале (`reply_to/2`), пачка — из одного канала.
  """
  def replies(messages) do
    case messages |> Enum.map(& &1.reply_to_id) |> Enum.reject(&is_nil/1) do
      [] ->
        %{}

      ids ->
        channel_id = hd(messages).channel_id

        Repo.all(from m in Message, where: m.channel_id == ^channel_id and m.id in ^ids)
        |> Map.new(&{&1.id, &1})
    end
  end

  @doc "Авторы, упомянутые и авторы ответов пачки."
  def user_ids(messages, replies) do
    (Enum.map(messages, & &1.author_id) ++
       Enum.flat_map(messages, & &1.mention_user_ids) ++
       Enum.map(Map.values(replies), & &1.author_id))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @doc """
  Карточки людей пачки — из кеша (Р311, шаг 4), промахи — одним запросом. Сбрасывает
  `Kitsulan.Identity.user_changed/1`: правка профиля, администратор, удаление учётной записи.
  """
  @spec users([non_neg_integer()]) :: [User.t()]
  def users([]), do: []

  def users(user_ids) do
    user_ids
    |> Enum.map(&{:user_card, &1})
    |> Kitsulan.Cache.fetch_many(
      fn keys ->
        ids = for {:user_card, id} <- keys, do: id

        Repo.all(from u in User, where: u.id in ^ids)
        |> Map.new(&{{:user_card, &1.id}, &1})
      end,
      deps: fn user -> [{:user, user.id}] end,
      ttl: :timer.minutes(10)
    )
    |> Map.values()
  end

  defp held_until(%{"node_until" => unix}) when is_integer(unix), do: DateTime.from_unix!(unix)
  defp held_until(_file), do: nil

  # Упоминания сообщения — строками (Р311).
  defp put_mentions!(message, users, roles) do
    key = %{channel_id: message.channel_id, message_id: message.id}

    if users != [],
      do: Repo.insert_all("message_user_mentions", Enum.map(users, &Map.put(key, :user_id, &1)))

    if roles != [],
      do: Repo.insert_all("message_role_mentions", Enum.map(roles, &Map.put(key, :role_id, &1)))

    :ok
  end

  defp mention_rows(table, message),
    do:
      from(r in table,
        where: r.channel_id == ^message.channel_id and r.message_id == ^message.id
      )

  # --- Внутреннее ---

  # Прежний текст и когда он появился — создание или прошлая правка.
  defp keep_revision!(message) do
    Repo.insert!(%Revision{
      id: Snowflake.next_id(),
      channel_id: message.channel_id,
      message_id: message.id,
      content: message.content,
      created_at: message.edited_at || message.inserted_at
    })

    # Сотая версия с конца — граница; всё старше уходит.
    boundary =
      Repo.one(
        from r in Revision,
          where: r.channel_id == ^message.channel_id and r.message_id == ^message.id,
          order_by: [desc: r.created_at],
          offset: ^(@max_revisions - 1),
          limit: 1,
          select: r.created_at
      )

    if boundary do
      Repo.delete_all(
        from r in Revision,
          where: r.channel_id == ^message.channel_id and r.message_id == ^message.id,
          where: r.created_at < ^boundary
      )
    end
  end

  defp reacted?(message, user_id, emoji),
    do: Repo.exists?(reaction_query(message, user_id, emoji))

  defp reaction_query(message, user_id, emoji) do
    from r in Reaction,
      where: r.channel_id == ^message.channel_id and r.message_id == ^message.id,
      where: r.user_id == ^user_id and r.emoji == ^emoji
  end

  defp pinned_count(channel_id) do
    Repo.aggregate(
      from(m in Message, where: m.channel_id == ^channel_id and not is_nil(m.pinned_at)),
      :count
    )
  end

  # Реакция ставится (+1) или снимается (-1): строка реакции, сводка в
  # сообщении, `pts`, журнал.
  defp react!(message, user_id, emoji, delta) do
    if delta > 0 do
      Repo.insert!(%Reaction{
        channel_id: message.channel_id,
        message_id: message.id,
        user_id: user_id,
        emoji: emoji
      })
    else
      Repo.delete_all(reaction_query(message, user_id, emoji))
    end

    # Сводку в базе ведёт триггер (Р311); здесь — только число для события.
    {_emojis, _counts, count} =
      summary(message.reaction_emojis, message.reaction_counts, emoji, delta)

    pts = touch!(message)

    %{
      channel_id: message.channel_id,
      message_id: message.id,
      user_id: user_id,
      emoji: emoji,
      added: delta > 0,
      count: count,
      pts: pts
    }
  end

  # Все реакции (`emoji` nil) или все одним эмодзи — из строк и из сводки.
  defp clear!(message, emoji) do
    rows =
      from r in Reaction,
        where: r.channel_id == ^message.channel_id and r.message_id == ^message.id

    # Сводку в базе ведёт триггер (Р311).
    case emoji do
      nil -> Repo.delete_all(rows)
      emoji -> Repo.delete_all(from r in rows, where: r.emoji == ^emoji)
    end

    %{
      channel_id: message.channel_id,
      message_id: message.id,
      emoji: emoji || "",
      pts: touch!(message)
    }
  end

  # Новый эмодзи — в конец сводки; эмодзи без реакций уходит.
  defp summary(emojis, counts, emoji, delta) do
    case Enum.find_index(emojis, &(&1 == emoji)) do
      nil ->
        {emojis ++ [emoji], counts ++ [delta], delta}

      index ->
        case Enum.at(counts, index) + delta do
          0 -> {List.delete_at(emojis, index), List.delete_at(counts, index), 0}
          count -> {emojis, List.replace_at(counts, index, count), count}
        end
    end
  end

  defp set_pin!(message, user_id, pinned_at) do
    message |> Ecto.Changeset.change(pinned_at: pinned_at) |> Repo.update!()

    %{
      channel_id: message.channel_id,
      message_id: message.id,
      user_id: user_id,
      pinned_at: pinned_at,
      pts: touch!(message)
    }
  end

  # Сообщение изменилось: следующий `pts` и `:upsert` в журнале.
  defp touch!(message) do
    pts = bump_pts(message.channel_id, nil)
    record_change(message.channel_id, pts, :upsert, [message.id])
    pts
  end

  @doc """
  Генератор узла — позже последних id каналов сообщества (Р313). Процесс
  сообщества стартует на узле, чей генератор мог отстать (другой узел
  кластера, отставшие часы): дальше его id больше всех выданных в сообществе,
  и рубеж вступления (`Kitsulan.Snowflake.fence/0`) отделяет прошлое.
  """
  @spec catch_up_guild(non_neg_integer()) :: :ok
  def catch_up_guild(guild_id) do
    last =
      Repo.one(
        from s in ChannelState,
          join: c in "guild_channels",
          on: c.id == s.channel_id,
          where: c.guild_id == ^guild_id,
          select: max(s.last_issued_id)
      )

    if is_integer(last) and last > 0, do: Snowflake.advance_past(last)
    :ok
  end

  # Следующий pts канала; `{:set, id}` заодно ставит последнее сообщение.
  defp bump_pts(channel_id, last) do
    {on_conflict, initial_last} =
      case last do
        {:set, id} ->
          {from(s in ChannelState, update: [inc: [pts: 1], set: [last_message_id: ^id]]), id}

        nil ->
          {from(s in ChannelState, update: [inc: [pts: 1]]), 0}
      end

    {1, [%{pts: pts}]} =
      Repo.insert_all(
        ChannelState,
        [%{channel_id: channel_id, pts: 1, last_message_id: initial_last}],
        on_conflict: on_conflict,
        conflict_target: :channel_id,
        returning: [:pts]
      )

    pts
  end

  defp record_change(channel_id, pts, op, ids) do
    Repo.insert!(%Change{channel_id: channel_id, pts: pts, op: op, message_ids: ids})
  end
end
