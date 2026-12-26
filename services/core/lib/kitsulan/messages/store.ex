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

  alias Kitsulan.{Error, Files, Repo, Snowflake}
  alias Kitsulan.Files.Releaser
  alias Kitsulan.Guilds.Emojis
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.{ChannelState, Embeds, Emoji, Message, Reaction, Torrents}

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
        {:error, Error.invalid("content", "пустое сообщение", reason: :required)}

      String.length(content) > @max_content ->
        {:error,
         Error.new(:limit_exceeded, "сообщение длиннее #{@max_content} символов",
           reason: :message_too_long,
           params: %{max: @max_content}
         )}

      true ->
        {:ok, Emojis.own_content(content, author_id)}
    end
  end

  @doc "Есть ли у сообщения, кроме текста, что показать — вложения или стикеры: тогда текст можно стереть (Р352)."
  @spec payload?(Message.t()) :: boolean()
  def payload?(%Message{} = message), do: message.attachments != [] or message.stickers != []

  @doc "Пересылку (Р351) не правят — ни текст, ни вложения: снимок неизменен, своего у неё нет."
  @spec not_forward(Message.t()) :: :ok | {:error, Error.t()}
  def not_forward(%Message{forward: %{}}),
    do: {:error, Error.new(:permission_denied, "пересылку не правят")}

  def not_forward(%Message{}), do: :ok

  def reply_author(channel_id, message_id) do
    Repo.one(
      from m in Message,
        where: m.channel_id == ^channel_id and m.id == ^message_id and is_nil(m.webhook),
        select: m.author_id
    )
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
  превью ответа (как у `replies/1`) и кому упоминание засчитано — с готовой отметкой для события
  (`t:Kitsulan.Messages.ReadStates.mark/0`; непрочитанное досчитывает сессия получателя).
  """
  @spec send!(map(), non_neg_integer() | nil, %{non_neg_integer() => struct()}) :: %{
          message: Message.t(),
          pts: pos_integer(),
          replies: %{non_neg_integer() => Message.t()},
          notified: %{non_neg_integer() => Kitsulan.Messages.ReadStates.mark()}
        }
  def send!(%{channel_id: channel_id, author_id: author_id} = fields, guild_id, joined \\ %{}) do
    message = struct(Message, fields)

    # Сведения `.torrent`-вложения (Р357) уже стали `torrents`: в строку вложения они не идут.
    message = %{message | attachments: Enum.map(message.attachments, &Map.delete(&1, "torrent"))}

    # Первое сообщение поста использует id только что созданного потока.
    candidate = Map.get(fields, :starter_id) || Snowflake.next_id()
    {:ok, nonce} = Ecto.Type.dump(Kitsulan.UInt64, message.nonce)
    {:ok, kind} = Ecto.Type.dump(Message.__schema__(:type, :kind), message.kind)

    {notified, reads} =
      joined
      |> Enum.map(fn {user_id, member} ->
        {user_id, Kitsulan.Messages.ReadStates.default_last_read(member)}
      end)
      |> Enum.unzip()

    insert = fn ->
      Repo.query!(
        "SELECT * FROM send_message($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17, $18, $19)",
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
          reads,
          message.forward,
          message.notification_nsfw
        ]
      )
    end

    # Личные каналы считают все сообщения непрочитанными, это не упоминания.
    inbox = guild_id != nil and notified != []
    push = notified != [] and message.kind == :default and Kitsulan.Push.Web.config() != nil

    %{
      rows: [
        [id, pts, at, reply_id, reply_author, reply_content, reply_file, counted, reads, mentions]
      ]
    } =
      if message.torrents == [] and not inbox and not push do
        insert.()
      else
        {:ok, result} =
          Repo.transaction(fn ->
            %{rows: [[id, _, at, _, _, _, _, delivered | _]]} = result = insert.()

            if push, do: Kitsulan.Push.enqueue!(delivered, guild_id, channel_id, id)

            if inbox,
              do:
                Kitsulan.Messages.Inbox.deliver!(delivered, guild_id, channel_id, id, at, message)

            if message.torrents != [],
              do:
                set_torrents!(
                  channel_id,
                  id,
                  Files.namespace(guild_id || 0, channel_id),
                  message.torrents
                )

            result
          end)

        if message.torrents != [], do: Releaser.kick()
        result
      end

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
      notified:
        Map.new(Enum.zip([counted, reads, mentions]), fn {user_id, last_read, mention_count} ->
          {user_id, %{last_read: last_read, mention_count: mention_count, unread: nil}}
        end)
    }
  end

  @doc """
  Правка — один вызов функции базы `edit_message` (Р311, шаг 4): прежний текст — в версии (если
  текст изменился; до #{@max_revisions}, Р48), строка, `pts`, журнал. `changes` — упоминания
  (`mention_user_ids`, `mention_role_ids`, `mention_everyone`); не изменились — строки упоминаний не
  трогаются. Превью ссылок, которых в новом тексте нет, уходят — ссылки на их картинки снимаются
  (Ш6в). Торренты (Р357, `torrents` и неймспейс канала `namespace`) — той же транзакцией, если
  изменились.
  """
  @spec update!(Message.t(), String.t(), integer(), keyword()) :: {Message.t(), pos_integer()}
  def update!(%Message{} = message, content, issued_at_ms, changes \\ []) do
    embeds = Embeds.kept(message.embeds, content)
    users = Keyword.get(changes, :mention_user_ids, message.mention_user_ids)
    roles = Keyword.get(changes, :mention_role_ids, message.mention_role_ids)
    everyone = Keyword.get(changes, :mention_everyone, message.mention_everyone)
    issued_at = Kitsulan.Time.from_ms(issued_at_ms)
    torrents = Keyword.get(changes, :torrents, message.torrents)

    edit = fn ->
      Repo.query!(
        "SELECT * FROM edit_message($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)",
        [
          message.channel_id,
          message.id,
          content,
          issued_at,
          embeds,
          message.embeds -- embeds,
          Snowflake.next_id(),
          if(users == message.mention_user_ids, do: nil, else: users),
          if(roles == message.mention_role_ids, do: nil, else: roles),
          everyone
        ]
      )
    end

    %{rows: [[pts, edited_at]]} =
      with_torrents(message, torrents, Keyword.get(changes, :namespace), edit)

    {%{
       message
       | content: content,
         torrents: torrents,
         edited_at: edited_at,
         edit_issued_at: issued_at,
         embeds: embeds,
         mention_user_ids: users,
         mention_role_ids: roles,
         mention_everyone: everyone
     }, pts}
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
  Убрать вложение номер `index` (Р352) — один вызов функции базы `remove_message_attachment`: строка
  уходит (ссылка на файл — в очередь снятия триггером), следующие сдвигаются на её место, признаки поиска
  по вложениям пересчитываются, сообщение изменено (`edited_at`), `pts` и журнал. Проверки — у вызывающего.
  """
  @spec remove_attachment!(Message.t(), non_neg_integer()) :: {Message.t(), pos_integer()}
  def remove_attachment!(%Message{} = message, index) do
    attachments = List.delete_at(message.attachments, index)

    # Торрент, пришедший с этим `.torrent`-вложением (Р357), уходит вместе с ним.
    torrents = Torrents.without_attachment(message.torrents, attachments)
    namespace = Enum.at(message.attachments, index)["ns"]

    remove = fn ->
      Repo.query!("SELECT * FROM remove_message_attachment($1, $2, $3)", [
        message.channel_id,
        message.id,
        index
      ])
    end

    %{rows: [[pts, edited_at]]} = with_torrents(message, torrents, namespace, remove)

    {%{
       message
       | attachments: attachments,
         torrents: torrents,
         edited_at: edited_at,
         has_file: attachments != []
     }, pts}
  end

  # --- Новостные каналы (Р359, `Kitsulan.News`) ---

  @doc """
  Опубликовать сообщение подписчикам — функцией потока `publish_message`: отметка, `pts` и журнал,
  доставка каждому подписчику — в очередь `crosspost_ops`. Ответ — сообщение с отметкой и `pts`; уже
  опубликовано — `pts` 0.
  """
  @spec publish!(Message.t()) :: {Message.t(), non_neg_integer()}
  def publish!(%Message{} = message) do
    %{rows: [[pts]]} =
      Repo.query!("SELECT publish_message($1, $2)", [message.channel_id, message.id])

    {:ok, published} = fetch(message.channel_id, message.id)
    {published, pts}
  end

  @doc """
  Копия публикации в канале-получателе — функцией `deliver_crosspost`: без автора, упоминаний и
  прочитанного. `copy` — "content", "attachments", "stickers", "embeds", "crosspost" (как в `Message`),
  `follow_id`, `source_channel_id`, `source_message_id`.
  """
  @spec deliver_crosspost!(non_neg_integer(), non_neg_integer(), map()) ::
          %{message: Message.t(), pts: pos_integer()}
  def deliver_crosspost!(channel_id, guild_id, copy) do
    candidate = Snowflake.next_id()

    %{rows: [[id, pts, _at]]} =
      Repo.query!(
        "SELECT * FROM deliver_crosspost($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)",
        [
          channel_id,
          guild_id,
          candidate,
          copy.content,
          copy.attachments,
          copy.stickers,
          copy.embeds,
          copy.crosspost,
          copy.follow_id,
          copy.source_channel_id,
          copy.source_message_id
        ]
      )

    if id != candidate, do: Snowflake.advance_past(id)
    {:ok, message} = fetch(channel_id, id)
    %{message: message, pts: pts}
  end

  @doc """
  Копия вслед за исходным — функцией `sync_crosspost`: текст, превью, источник, убрать вложения на местах
  `remove`. Копии уже нет — nil.
  """
  @spec sync_crosspost!(non_neg_integer(), non_neg_integer(), map()) ::
          {Message.t(), pos_integer()} | nil
  def sync_crosspost!(channel_id, message_id, changes) do
    case Repo.query!("SELECT * FROM sync_crosspost($1, $2, $3, $4, $5, $6)", [
           channel_id,
           message_id,
           changes.content,
           changes.embeds,
           changes.crosspost,
           changes.remove
         ]) do
      %{rows: [[pts, _edited_at]]} ->
        {:ok, message} = fetch(channel_id, message_id)
        {message, pts}

      %{rows: []} ->
        nil
    end
  end

  @doc "«Канал подписан на новости» — функцией `add_follow_message`: автор — кто подписал, ему — прочитано."
  @spec add_follow_message!(non_neg_integer(), non_neg_integer(), non_neg_integer(), map()) ::
          %{message: Message.t(), pts: pos_integer()}
  def add_follow_message!(channel_id, guild_id, author_id, follow) do
    candidate = Snowflake.next_id()

    %{rows: [[id, pts, _at]]} =
      Repo.query!("SELECT * FROM add_follow_message($1, $2, $3, $4, $5)", [
        channel_id,
        guild_id,
        author_id,
        candidate,
        follow
      ])

    if id != candidate, do: Snowflake.advance_past(id)
    {:ok, message} = fetch(channel_id, id)
    %{message: message, pts: pts}
  end

  @doc """
  Системное сообщение веток (Р360) — функцией `add_thread_notice`: `kind` — `:thread_created`,
  `:thread_member_added` или `:thread_member_removed`, `notice` — "thread_id", "name", "user_id"; автору —
  прочитано.
  """
  @spec add_thread_notice!(non_neg_integer(), non_neg_integer(), non_neg_integer(), atom(), map()) ::
          %{message: Message.t(), pts: pos_integer()}
  def add_thread_notice!(channel_id, guild_id, author_id, kind, notice) do
    candidate = Snowflake.next_id()
    {:ok, code} = Ecto.Type.dump(Message.__schema__(:type, :kind), kind)

    %{rows: [[id, pts, _at]]} =
      Repo.query!("SELECT * FROM add_thread_notice($1, $2, $3, $4, $5, $6)", [
        channel_id,
        guild_id,
        author_id,
        candidate,
        code,
        notice
      ])

    if id != candidate, do: Snowflake.advance_past(id)
    {:ok, message} = fetch(channel_id, id)
    %{message: message, pts: pts}
  end

  @doc """
  «Участник вошёл» (паритет 2.3, Р364) — в системном канале сообщества функцией `add_join_notice`: автор —
  вошедший, текста нет; ему — прочитано.
  """
  @spec add_join_notice!(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          %{message: Message.t(), pts: pos_integer()}
  def add_join_notice!(channel_id, guild_id, user_id) do
    candidate = Snowflake.next_id()

    %{rows: [[id, pts, _at]]} =
      Repo.query!("SELECT * FROM add_join_notice($1, $2, $3, $4)", [
        channel_id,
        guild_id,
        user_id,
        candidate
      ])

    if id != candidate, do: Snowflake.advance_past(id)
    {:ok, message} = fetch(channel_id, id)
    %{message: message, pts: pts}
  end

  @doc "Упоминание ролей в ветке добавило в неё не всех (Р360) — отметка у только что отправленного."
  @spec mark_thread_roles_capped!(Message.t()) :: Message.t()
  def mark_thread_roles_capped!(%Message{} = message) do
    Repo.query!("SELECT mark_thread_roles_capped($1, $2)", [message.channel_id, message.id])
    %{message | thread_roles_capped: true}
  end

  @doc """
  Сообщение изменилось не своей строкой (из него создали ветку или её удалили, Р360): следующий `pts` и
  запись в журнале — клиенты догоняют сообщение с новой сводкой ветки. Ответ — сообщение и `pts`.
  """
  @spec touch!(non_neg_integer(), non_neg_integer()) :: {Message.t(), pos_integer()}
  def touch!(channel_id, message_id) do
    %{rows: [[pts]]} = Repo.query!("SELECT touch_message($1, $2)", [channel_id, message_id])
    {:ok, message} = fetch(channel_id, message_id)
    {message, pts}
  end

  # Запись потока и торренты сообщения (Р357) — одной транзакцией, если торренты изменились; новые
  # ссылки на рой очередь доносит сразу.
  defp with_torrents(%Message{torrents: torrents}, torrents, _namespace, write), do: write.()

  defp with_torrents(message, torrents, namespace, write) do
    {:ok, result} =
      Repo.transaction(fn ->
        result = write.()
        set_torrents!(message.channel_id, message.id, namespace, torrents)
        result
      end)

    Releaser.kick()
    result
  end

  defp set_torrents!(channel_id, message_id, namespace, torrents) do
    Repo.query!("SELECT set_message_torrents($1, $2, $3, $4)", [
      channel_id,
      message_id,
      namespace,
      torrents
    ])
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

  @doc """
  Удаление пачки — один вызов функции базы `delete_messages` (Р311, шаг 4): строки — с версиями,
  упоминаниями, реакциями и вложениями каскадом; ссылки на файлы вложений и картинки превью — в
  очередь снятия (Р205; вложения — триггером); последнее сообщение, `pts`, надгробие.
  """
  @spec delete!(non_neg_integer(), [non_neg_integer()]) :: pos_integer()
  def delete!(channel_id, ids) do
    %{rows: [[pts, _deleted]]} =
      Repo.query!("SELECT * FROM delete_messages($1, $2)", [channel_id, ids])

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
         do: react(channel_id, message_id, user_id, emoji, true)
  end

  @doc "Снять реакцию `user_id`. Её нет — `:unchanged`. Права проверил писатель."
  @spec remove_reaction(non_neg_integer(), non_neg_integer(), non_neg_integer(), String.t()) ::
          {:ok, change()} | {:error, Error.t()}
  def remove_reaction(channel_id, message_id, user_id, emoji) do
    with {:ok, emoji} <- removable_emoji(emoji),
         do: react(channel_id, message_id, user_id, emoji, false)
  end

  # Реакция — один вызов функции базы `react` (Р311, шаг 4): сообщение есть, тот же ключ своего
  # эмодзи, повтор, предел разных эмодзи, `pts` и журнал.
  defp react(channel_id, message_id, user_id, emoji, add) do
    %{rows: [[status, key, count, pts]]} =
      Repo.query!("SELECT * FROM react($1, $2, $3, $4, $5, $6, $7)", [
        channel_id,
        message_id,
        user_id,
        emoji,
        custom_id(emoji),
        add,
        @max_reactions
      ])

    case status do
      "changed" ->
        {:ok,
         {:changed,
          %{
            channel_id: channel_id,
            message_id: message_id,
            user_id: user_id,
            emoji: key,
            added: add,
            count: count,
            pts: pts
          }}}

      "unchanged" ->
        {:ok, :unchanged}

      "limit" ->
        {:error,
         Error.new(:limit_exceeded, "у сообщения уже #{@max_reactions} разных реакций",
           reason: :reaction_limit,
           params: %{max: @max_reactions}
         )}

      "not_found" ->
        {:error, Error.new(:not_found, "сообщение не найдено")}
    end
  end

  defp custom_id(emoji) do
    case Emojis.custom_id(emoji) do
      {:ok, id} -> id
      :not_custom -> nil
    end
  end

  @doc """
  Снять все реакции сообщения (`emoji` — `nil`) или все одним эмодзи (Р294). Снимать нечего —
  `:unchanged`. Права проверил писатель.
  """
  @spec clear_reactions(non_neg_integer(), non_neg_integer(), String.t() | nil) ::
          {:ok, change()} | {:error, Error.t()}
  def clear_reactions(channel_id, message_id, emoji) do
    with {:ok, emoji} <- clearable_emoji(emoji) do
      %{rows: [[status, key, pts]]} =
        Repo.query!("SELECT * FROM clear_reactions($1, $2, $3, $4)", [
          channel_id,
          message_id,
          emoji,
          emoji && custom_id(emoji)
        ])

      case status do
        "changed" ->
          {:ok,
           {:changed,
            %{channel_id: channel_id, message_id: message_id, emoji: key || "", pts: pts}}}

        "unchanged" ->
          {:ok, :unchanged}

        "not_found" ->
          {:error, Error.new(:not_found, "сообщение не найдено")}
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
  def pin(channel_id, message_id, user_id), do: set_pin(channel_id, message_id, user_id, true)

  @doc "Открепить. Не закреплено — `:unchanged`."
  @spec unpin(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, change()} | {:error, Error.t()}
  def unpin(channel_id, message_id, user_id), do: set_pin(channel_id, message_id, user_id, false)

  # Закреп — один вызов функции базы `pin_message` (Р311, шаг 4): сообщение есть, уже так, предел.
  defp set_pin(channel_id, message_id, user_id, pin) do
    %{rows: [[status, pinned_at, pts]]} =
      Repo.query!("SELECT * FROM pin_message($1, $2, $3, $4)", [
        channel_id,
        message_id,
        pin,
        @max_pins
      ])

    case status do
      "changed" ->
        {:ok,
         {:changed,
          %{
            channel_id: channel_id,
            message_id: message_id,
            user_id: user_id,
            pinned_at: pinned_at,
            pts: pts
          }}}

      "unchanged" ->
        {:ok, :unchanged}

      "limit" ->
        {:error,
         Error.new(:limit_exceeded, "в канале уже #{@max_pins} закреплённых",
           reason: :pin_limit,
           params: %{max: @max_pins}
         )}

      "not_found" ->
        {:error, Error.new(:not_found, "сообщение не найдено")}
    end
  end

  @doc "Закреплённые канала: сначала закреплённые последними."
  def pinned(channel_id, floor \\ 0) do
    Repo.all(
      from m in Message,
        where: m.channel_id == ^channel_id and m.id >= ^floor and not is_nil(m.pinned_at),
        order_by: [desc: m.pinned_at, desc: m.id]
    )
  end

  @doc "Сообщения глазами читателя: его реакции — для `Reaction.me`."
  @spec with_reactions([Message.t()], non_neg_integer()) :: [Message.t()]
  def with_reactions(messages, viewer) do
    case for(m <- messages, m.reaction_emojis != [], do: m) do
      [] ->
        messages

      reacted ->
        # Сообщения могут быть из разных каналов (`Messages.histories/2`): id уникален в пределах
        # инстанса (Р313), канал — для ключа таблицы.
        ids = Enum.map(reacted, & &1.id)
        channel_ids = reacted |> Enum.map(& &1.channel_id) |> Enum.uniq()

        mine =
          Repo.all(
            from r in Reaction,
              where: r.channel_id in ^channel_ids and r.message_id in ^ids,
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
        # Ответ — сообщение того же канала; пачка может быть из нескольких каналов.
        channel_ids = messages |> Enum.map(& &1.channel_id) |> Enum.uniq()

        Repo.all(from m in Message, where: m.channel_id in ^channel_ids and m.id in ^ids)
        |> Map.new(&{&1.id, &1})
    end
  end

  @doc "Авторы, упомянутые (и в снимках пересылок, Р351) и авторы ответов пачки."
  def user_ids(messages, replies) do
    (Enum.map(messages, & &1.author_id) ++
       Enum.flat_map(messages, & &1.mention_user_ids) ++
       Enum.flat_map(messages, &forward_mentions/1) ++
       Enum.flat_map(messages, &notice_user/1) ++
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

  defp forward_mentions(%{forward: %{"mention_user_ids" => ids}}) when is_list(ids), do: ids
  defp forward_mentions(_message), do: []

  # Кого добавили в ветку или убрали из неё (Р360) — его карточка рядом с сообщением.
  defp notice_user(%{thread_notice: %{"user_id" => user_id}}) when user_id not in [nil, 0],
    do: [user_id]

  defp notice_user(_message), do: []

  defp held_until(%{"node_until" => unix}) when is_integer(unix), do: DateTime.from_unix!(unix)
  defp held_until(_file), do: nil

  # Сообщение изменилось: следующий `pts` и `upsert` в журнале — функцией базы `touch_message`.
  defp touch!(message) do
    %{rows: [[pts]]} =
      Repo.query!("SELECT touch_message($1, $2)", [message.channel_id, message.id])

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
end
