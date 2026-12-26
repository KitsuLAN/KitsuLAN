defmodule Kitsulan.Messages do
  @moduledoc """
  Сообщения, история, синхронизация канала по `pts`, прочитанное
  (контракт — message.v1, docs/contracts/transport.md § 2.3).

  Изменения идут через писателя канала (Р37): процесс гильдии
  (`Kitsulan.Messages.Commands`) или, для личного канала (`guild_id` = 0),
  его процесс (`Kitsulan.Direct.Commands`). Чтение — история, догонка —
  выполняется в вызывающем процессе: у писателя берутся только права и
  люди, база читается без него.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Messages.History
  alias Kitsulan.Direct.Commands, as: DirectCommands
  alias Kitsulan.Direct.Server, as: DirectServer
  alias Kitsulan.Guilds.{Server, State}
  alias Kitsulan.Guilds.Channel, as: GuildChannel

  alias Kitsulan.Messages.{
    Change,
    ChannelState,
    Commands,
    Embeds,
    Message,
    ReadStates,
    Revision,
    Store,
    Stream
  }

  @history_default 50
  @history_max 100
  # Кто поставил реакцию — страницей, как у Fluxer (Р294).
  @reaction_users_default 25
  @reaction_users_max 100
  # Пачка `histories/2`: как у `POST /channels/messages/bulk` Fluxer.
  @histories_channels 25
  @histories_messages 250
  @changes_default 100
  @changes_max 500
  # Предел отставания догонки (Р105): по умолчанию и сверху — как у Telegram
  # по мобильной сети и по Wi-Fi.
  @lag_default 1_000
  @lag_max 5_000
  @too_long_messages 50

  # --- Изменения ---

  @doc """
  Кому принадлежит канал (Р90): id сообщества или 0 — личный. Запросы
  сообщений несут только канал; удалённого канала (Р85) уже нет.
  """
  #
  # Из кеша (Р311), без сброса: сообщество канала не меняется. Удалённый канал по старому маршруту
  # дойдёт до процесса сообщества, и тот ответит «канала нет»; новый канал до фиксации никому не
  # известен — «нет такого» под его id не запомнится. Отсутствие помнится 30 с.
  @spec route(non_neg_integer()) :: {:ok, non_neg_integer()} | {:error, Error.t()}
  def route(channel_id) do
    case Kitsulan.Cache.fetch({:route, channel_id}, fn -> load_route(channel_id) end) do
      {:ok, guild_id} -> {:ok, guild_id}
      :none -> {:error, Error.new(:not_found, "канал не найден")}
    end
  end

  defp load_route(channel_id) do
    query =
      from s in Stream,
        left_join: c in GuildChannel,
        on: c.id == s.id,
        left_join: t in Kitsulan.Threads.Thread,
        on: t.id == s.id,
        where: s.id == ^channel_id,
        select: {s.kind, c.guild_id, c.deleted_at, t.guild_id, t.deleted_at}

    case Repo.one(query) do
      {:direct, _, _, _, _} -> {:ok, 0}
      {:guild, guild_id, nil, _, _} -> {:ok, guild_id}
      # Ветка (Р360) — у сообщества её канала.
      {:thread, _, _, guild_id, nil} -> {:ok, guild_id}
      _ -> :none
    end
  end

  # После отправки, правки и возврата превью ссылки разворачиваются фоном (Ш6в).
  def send_message(guild_id, actor, channel_id, attrs) do
    checks =
      Kitsulan.Guilds.MediaFilter.prepare(
        guild_id,
        channel_id,
        actor,
        Map.get(attrs, :attachments, []),
        get_in(attrs, [:forward, "embeds"]) || []
      )

    if(guild_id == 0,
      do: DirectServer.run(channel_id, {DirectCommands, :send, [actor, attrs]}),
      else:
        at(
          guild_id,
          channel_id,
          {Commands, :send, [actor, channel_id, Map.put(attrs, :checks, checks)]}
        )
    )
    |> unfurl_after(guild_id)
  end

  def edit_message(guild_id, actor, channel_id, message_id, content, issued_at_ms) do
    if(guild_id == 0,
      do:
        DirectServer.run(
          channel_id,
          {DirectCommands, :edit, [actor, message_id, content, issued_at_ms]}
        ),
      else:
        at(
          guild_id,
          channel_id,
          {Commands, :edit, [actor, channel_id, message_id, content, issued_at_ms]}
        )
    )
    |> unfurl_after(guild_id)
  end

  @doc """
  Убрать превью ссылок сообщения или вернуть их (Р226). Ответ — `pts` изменения (повтор — 0) и
  сообщение; вернули — ссылки разворачиваются заново.
  """
  def suppress_embeds(guild_id, actor, channel_id, message_id, suppressed) do
    if(guild_id == 0,
      do:
        DirectServer.run(
          channel_id,
          {DirectCommands, :suppress_embeds, [actor, message_id, suppressed]}
        ),
      else:
        at(
          guild_id,
          channel_id,
          {Commands, :suppress_embeds, [actor, channel_id, message_id, suppressed]}
        )
    )
    |> case do
      {:ok, %{pts: pts, message: message}} = result when pts > 0 ->
        Embeds.schedule(guild_id, message)
        result

      result ->
        result
    end
  end

  @doc """
  Спойлер и описание вложения после отправки (Р290): `changes` — что поменять (`nil` — оставить).
  Ответ — `pts` изменения (повтор — 0) и сообщение.
  """
  def edit_attachment(guild_id, actor, channel_id, message_id, index, blake3, changes) do
    if guild_id == 0 do
      DirectServer.run(
        channel_id,
        {DirectCommands, :edit_attachment, [actor, message_id, index, blake3, changes]}
      )
    else
      at(
        guild_id,
        channel_id,
        {Commands, :edit_attachment, [actor, channel_id, message_id, index, blake3, changes]}
      )
    end
  end

  @doc """
  Убрать вложение из сообщения (Р352). Ответ — `pts` изменения, сообщение без вложения и `deleted` —
  было последним, что в сообщении было: удалено всё сообщение (`message` — nil).
  """
  def delete_attachment(guild_id, actor, channel_id, message_id, index, blake3) do
    if guild_id == 0 do
      DirectServer.run(
        channel_id,
        {DirectCommands, :delete_attachment, [actor, message_id, index, blake3]}
      )
    else
      at(
        guild_id,
        channel_id,
        {Commands, :delete_attachment, [actor, channel_id, message_id, index, blake3]}
      )
    end
  end

  @doc """
  Закрепить большое вложение на узле или открепить (Ш6г, Р229) — администратору инстанса, в канале,
  который он читает. Узел меняется до писателя канала (сеть не держит его команды); писатель не
  принял — изменение узла откатывается. Ответ — `pts` (0 — уже так) и сообщение.
  """
  def pin_attachment(guild_id, actor, channel_id, message_id, hash, pinned) do
    hex = Base.encode16(hash, case: :lower)

    with :ok <- History.authorize(guild_id, actor, channel_id, message_id),
         {:ok, message} <- Store.fetch(channel_id, message_id),
         {:ok, file} <- large_file(message, hex) do
      if file["pinned"] == true == pinned do
        {:ok, %{pts: 0, message: Store.with_reactors(message)}}
      else
        until = Kitsulan.Files.Placement.default_until()
        undo = fn -> Kitsulan.Files.hold(file["ns"], hash, %{pin: not pinned}) end

        with :ok <- node_pin(file, hash, pinned, until, undo) do
          case write_pin(guild_id, channel_id, message_id, hex, pinned, until) do
            {:ok, %{pts: pts}} = result when pts > 0 ->
              result

            other ->
              undo.()
              other
          end
        end
      end
    end
  end

  defp large_file(message, hex) do
    case Kitsulan.Files.Holds.large_file(message, hex) do
      {:ok, file} -> {:ok, file}
      :not_found -> {:error, Error.new(:not_found, "большого вложения нет")}
    end
  end

  # Закреп на узле; без копии закреплять нечего. Откреплённому без срока — срок, как при отправке.
  defp node_pin(file, hash, pinned, until, undo) do
    with {:ok, node} <- Kitsulan.Files.hold(file["ns"], hash, %{pin: pinned}) do
      cond do
        pinned and node["on_node"] == false ->
          undo.()

          {:error,
           Error.new(:failed_precondition, "копии на сервере уже нет: файл только торрентом",
             reason: :node_copy_gone
           )}

        not pinned and not is_integer(file["node_until"]) ->
          with {:ok, _} <- Kitsulan.Files.hold(file["ns"], hash, %{until: until}), do: :ok

        true ->
          :ok
      end
    end
  end

  defp write_pin(0, channel_id, message_id, hex, pinned, until),
    do:
      DirectServer.run(
        channel_id,
        {DirectCommands, :pin_attachment, [message_id, hex, pinned, until]}
      )

  defp write_pin(guild_id, channel_id, message_id, hex, pinned, until),
    do:
      at(
        guild_id,
        channel_id,
        {Commands, :pin_attachment, [channel_id, message_id, hex, pinned, until]}
      )

  @doc false
  # Карточки фоновой задачи (`Kitsulan.Messages.Embeds`) — писателю канала.
  def apply_embeds(guild_id, channel_id, message_id, content, fresh, checks \\ %{}) do
    if guild_id == 0,
      do:
        DirectServer.run(
          channel_id,
          {DirectCommands, :apply_embeds, [message_id, content, fresh]}
        ),
      else:
        at(
          guild_id,
          channel_id,
          {Commands, :apply_embeds, [channel_id, message_id, content, fresh, checks]}
        )
  end

  defp unfurl_after({:ok, %{message: %Message{} = message}} = result, guild_id) do
    Embeds.schedule(guild_id, message)
    result
  end

  defp unfurl_after(result, _guild_id), do: result

  def delete_messages(0, actor, channel_id, message_ids),
    do: DirectServer.run(channel_id, {DirectCommands, :delete, [actor, message_ids]})

  def delete_messages(guild_id, actor, channel_id, message_ids),
    do: at(guild_id, channel_id, {Commands, :delete, [actor, channel_id, message_ids]})

  @doc """
  Удалить сообщение из панели администратора инстанса (жалоба, Р365) — без прав сообщества и в личном
  канале тоже: ответ — сколько удалено (0 — его уже нет). Версию релиза — нет: её снимает снятие релиза.
  """
  @spec admin_delete(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, 0 | 1} | {:error, Error.t()}
  def admin_delete(0, channel_id, message_id),
    do: DirectServer.run(channel_id, {DirectCommands, :admin_delete, [message_id]})

  def admin_delete(guild_id, channel_id, message_id),
    do: at(guild_id, channel_id, {Commands, :admin_delete, [channel_id, message_id]})

  @doc "Пачка сообщений автора при бане (паритет 2.2): `Commands.purge_author/4`; ветка в архиве — тоже."
  def purge_author(guild_id, channel_id, author_id, since, actor),
    do: at(guild_id, channel_id, {Commands, :purge_author, [channel_id, author_id, since, actor]})

  # --- Реакции и закрепы (Р75): ответ — `pts` изменения, 0 — повтор ---

  def add_reaction(0, actor, channel_id, message_id, emoji),
    do: DirectServer.run(channel_id, {DirectCommands, :add_reaction, [actor, message_id, emoji]})

  def add_reaction(guild_id, actor, channel_id, message_id, emoji),
    do:
      at(guild_id, channel_id, {Commands, :add_reaction, [actor, channel_id, message_id, emoji]})

  # `user_id` — чью реакцию: 0 или свой — свою; чужую — с правом (Р294).
  def remove_reaction(0, actor, channel_id, message_id, emoji, user_id),
    do:
      DirectServer.run(
        channel_id,
        {DirectCommands, :remove_reaction, [actor, message_id, emoji, user_id]}
      )

  def remove_reaction(guild_id, actor, channel_id, message_id, emoji, user_id),
    do:
      at(
        guild_id,
        channel_id,
        {Commands, :remove_reaction, [actor, channel_id, message_id, emoji, user_id]}
      )

  @doc "Снять все реакции сообщения (`emoji` — `nil`) или все одним эмодзи (Р294)."
  def clear_reactions(0, actor, channel_id, _message_id, _emoji),
    do: DirectServer.run(channel_id, {DirectCommands, :clear_reactions, [actor]})

  def clear_reactions(guild_id, actor, channel_id, message_id, emoji),
    do:
      at(
        guild_id,
        channel_id,
        {Commands, :clear_reactions, [actor, channel_id, message_id, emoji]}
      )

  @doc """
  Кто поставил реакцию (Р294) — тем, кто читает канал: `{:ok, люди, есть_ещё}` по возрастанию id
  после `after_id`; `limit` 0 — #{@reaction_users_default}, не больше #{@reaction_users_max}.
  """
  def reaction_users(guild_id, viewer, channel_id, message_id, emoji, after_id, limit) do
    limit = clamp(limit, @reaction_users_default, @reaction_users_max)

    with :ok <- History.authorize(guild_id, viewer, channel_id, message_id),
         do: Store.reaction_users(channel_id, message_id, emoji, after_id, limit)
  end

  def pin_message(0, actor, channel_id, message_id),
    do: DirectServer.run(channel_id, {DirectCommands, :pin, [actor, message_id]})

  def pin_message(guild_id, actor, channel_id, message_id),
    do: at(guild_id, channel_id, {Commands, :pin, [actor, channel_id, message_id]})

  def unpin_message(0, actor, channel_id, message_id),
    do: DirectServer.run(channel_id, {DirectCommands, :unpin, [actor, message_id]})

  def unpin_message(guild_id, actor, channel_id, message_id),
    do: at(guild_id, channel_id, {Commands, :unpin, [actor, channel_id, message_id]})

  @doc """
  Есть ли у человека права `permissions` в канале — вне команды: для паспортов
  вложений (Ш6а). В личном канале — участие.
  """
  @spec authorize(non_neg_integer(), non_neg_integer(), non_neg_integer(), [atom()]) ::
          :ok | {:error, Error.t()}
  def authorize(guild_id, viewer, channel_id, permissions) do
    with {:ok, member} <- access(guild_id, viewer, channel_id, permissions) do
      if guild_id == 0 and :attach_files in permissions and
           match?(%Kitsulan.Direct.Participant{}, member) and
           not is_nil(Kitsulan.Direct.bot_access(viewer, member.peer_id)) do
        {:error, Error.new(:permission_denied, "В ЛС ботов доступен только текст")}
      else
        :ok
      end
    end
  end

  @doc "Закреплённые канала — тем, кто читает канал; сначала закреплённые последними."
  def pinned(guild_id, viewer, channel_id) do
    with {:ok, floor} <- History.floor(guild_id, viewer, channel_id) do
      {:ok, batch(guild_id, channel_id, Store.pinned(channel_id, floor), viewer, floor)}
    end
  end

  # Визит не расширяет обычный access/4. Нижняя граница применяется до пагинации,
  # в том числе к around_id. Вложений, цитат старых сообщений и профилей участников нет.
  def visit_history(guild_id, viewer, channel_id, anchor, limit) do
    with {:ok, :read} <- Kitsulan.Guilds.Visit.access(guild_id, viewer, channel_id) do
      {rows, older, newer} =
        page(visit_query(channel_id), anchor, clamp(limit, @history_default, @history_max))

      {:ok,
       %{
         messages: Enum.map(rows, &visit_timestamp/1),
         users: visit_authors(rows),
         has_older: older,
         has_newer: newer
       }}
    end
  end

  defp visit_since, do: DateTime.add(DateTime.utc_now(), -7, :day)

  defp visit_query(channel) do
    since = visit_since()

    from m in Message,
      where: m.channel_id == ^channel and m.inserted_at >= ^since and m.content != "",
      select: struct(m, [:channel_id, :id, :author_id, :content, :edited_at, :inserted_at])
  end

  defp visit_timestamp(m),
    do: %{m | visit_inserted_at_ms: DateTime.to_unix(m.inserted_at, :millisecond)}

  defp visit_authors(rows),
    do: rows |> Enum.map(& &1.author_id) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Store.users()

  def visit_event(guild, user, channel, kind, id) do
    with {:ok, :read} <- Kitsulan.Guilds.Visit.access(guild, user, channel) do
      case kind do
        :messages_deleted ->
          since = visit_since()
          ids = for {mid, at} <- id, DateTime.compare(at, since) != :lt, do: mid
          if ids != [], do: {:messages_deleted, channel, ids, 0}

        _ ->
          case Repo.one(from m in visit_query(channel), where: m.id == ^id) do
            nil ->
              nil

            m ->
              {kind, visit_timestamp(m), 0,
               %{members: [], users: visit_authors([m]), replies: %{}}}
          end
      end
    else
      _ -> nil
    end
  end

  # --- История ---

  @doc """
  Страница истории по id: `{:before_id, id}`, `{:after_id, id}`,
  `{:around_id, id}` или `nil` — последние. Сообщения — по возрастанию id.
  """
  def history(guild_id, viewer, channel_id, anchor, limit) do
    limit = clamp(limit, @history_default, @history_max)

    with {:ok, floor} <- History.floor(guild_id, viewer, channel_id) do
      base = from m in Message, where: m.channel_id == ^channel_id and m.id >= ^floor
      {messages, has_older, has_newer} = page(base, anchor, limit)
      starter = if has_older, do: nil, else: thread_starter(guild_id, viewer, channel_id)

      # Исходное сообщение ветки (Р360) — со своими людьми, отдельно от страницы.
      result = batch(guild_id, channel_id, List.wrap(starter) ++ messages, viewer, floor)

      {:ok,
       Map.merge(result, %{
         has_older: has_older,
         has_newer: has_newer,
         messages: if(starter, do: tl(result.messages), else: result.messages),
         thread_starter: if(starter, do: hd(result.messages))
       })}
    end
  end

  @doc """
  Исходное сообщение ветки из сообщения (Р360) — в её канале, если `viewer` читает его историю; иначе (не
  ветка, без сообщения, исходное удалено, истории канала не прочесть) — nil.
  """
  @spec thread_starter(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          Message.t() | nil
  def thread_starter(0, _viewer, _channel_id), do: nil

  def thread_starter(guild_id, viewer, channel_id) do
    with %{from_message: true, parent_id: parent_id} <-
           Repo.get(Kitsulan.Threads.Thread, channel_id),
         :ok <- History.authorize(guild_id, viewer, parent_id, channel_id),
         {:ok, message} <- Store.fetch(parent_id, channel_id) do
      message
    else
      _ -> nil
    end
  end

  @doc """
  Окна истории нескольких каналов одним вызовом — предпросмотр непрочитанного.
  `requests` — `[{channel_id, anchor, limit}]` как у `history/5`. Пачка
  проверяется целиком (до #{@histories_channels} каналов, каждый — один раз,
  окна вместе — до #{@histories_messages} сообщений); ответ — по каналу в
  порядке запроса: `{:ok, {guild_id, page}}` или `{:error, Error}`, как
  ответил бы `history/5`.
  """
  def histories(viewer, requests) do
    with :ok <- check_histories(requests) do
      routes = Map.new(requests, fn {channel_id, _, _} -> {channel_id, route(channel_id)} end)
      allowed = allowed(viewer, routes)

      pages =
        pages(
          for {channel_id, anchor, limit} <- requests,
              {:ok, floor} <- [Map.get(allowed, channel_id)],
              do: {channel_id, anchor, clamp(limit, @history_default, @history_max), floor}
        )

      messages =
        pages |> Map.values() |> Enum.flat_map(&elem(&1, 0)) |> Store.with_reactions(viewer)

      replies = Store.replies(messages)
      users = messages |> Store.user_ids(replies) |> Store.users() |> Map.new(&{&1.id, &1})
      members = members(routes, allowed, Map.keys(users))
      states = channel_states(Map.keys(pages))
      by_channel = Enum.group_by(messages, & &1.channel_id)

      {:ok,
       Enum.map(requests, fn {channel_id, _anchor, _limit} ->
         with {:ok, guild_id} <- routes[channel_id],
              {:ok, floor} <- allowed[channel_id] do
           {_messages, has_older, has_newer} = pages[channel_id]
           page_messages = Map.get(by_channel, channel_id, [])
           page_replies = Map.take(replies, Enum.map(page_messages, & &1.reply_to_id))
           user_ids = Store.user_ids(page_messages, page_replies)

           {:ok,
            {guild_id,
             %{
               has_older: has_older,
               has_newer: has_newer,
               messages: page_messages,
               replies: page_replies,
               users: users |> Map.take(user_ids) |> Map.values(),
               members: members |> Map.get(guild_id, %{}) |> Map.take(user_ids) |> Map.values(),
               state: visible_state(states[channel_id] || empty_state(channel_id), floor)
             }}}
         end
       end)}
    end
  end

  # Права пачки: по вызову процесса на сообщество (а не на канал), личные каналы — каждый у своего.
  defp allowed(viewer, routes) do
    routes
    |> Enum.flat_map(fn
      {channel_id, {:ok, guild_id}} -> [{guild_id, channel_id}]
      _ -> []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.flat_map(fn
      {0, channel_ids} ->
        for channel_id <- channel_ids do
          {channel_id, History.floor(0, viewer, channel_id)}
        end

      {guild_id, channel_ids} ->
        result =
          Server.run(guild_id, {__MODULE__, :channel_checks_command, [viewer, channel_ids]})

        case result do
          {:ok, checks} -> Map.to_list(checks)
          {:error, _} = error -> Enum.map(channel_ids, &{&1, error})
        end
    end)
    |> Map.new()
  end

  # Страницы всех каналов пачки — одним запросом (Р311 шаг 5): по каналу две стороны от якоря — старше
  # (по убыванию id) и новее (по возрастанию), с запасом в одно сообщение, чтобы знать, есть ли ещё; как
  # `page/3` у одного канала. Ответ — `%{канал => {сообщения по возрастанию, есть старше, есть новее}}`.
  @max_id 9_223_372_036_854_775_807

  defp pages([]), do: %{}

  defp pages(wanted) do
    bounds =
      Enum.map(wanted, fn {channel_id, anchor, limit, floor} ->
        {channel_id, sides(anchor, limit), floor}
      end)

    %{columns: [_side | columns], rows: rows} =
      Repo.query!(
        """
        SELECT r.* FROM unnest($1::bigint[], $2::bigint[], $3::int[], $4::bigint[], $5::int[], $6::bigint[])
          AS c(id, older_than, older_limit, newer_than, newer_limit, first_id)
        CROSS JOIN LATERAL (
          (SELECT 0 AS side, o.* FROM message_views o
           WHERE o.channel_id = c.id AND o.id >= c.first_id AND o.id < c.older_than ORDER BY o.id DESC LIMIT c.older_limit)
          UNION ALL
          (SELECT 1 AS side, n.* FROM message_views n
           WHERE n.channel_id = c.id AND n.id >= c.first_id AND n.id > c.newer_than ORDER BY n.id ASC LIMIT c.newer_limit)
        ) r
        """,
        bounds
        |> Enum.map(fn {channel_id, {ot, ol, nt, nl}, floor} ->
          [channel_id, ot, ol, nt, nl, floor]
        end)
        |> Enum.zip_with(& &1)
      )

    # Стороны — прямо по представлению: обход по индексу собирает упоминания, реакции и вложения только
    # отобранных строк. «Сначала id, потом представление» Postgres соединяет хешем по всему каналу —
    # медленнее (замер шага 5.3 в плане). Порядок внутри стороны — здесь.
    sides =
      rows
      |> Enum.group_by(
        fn [side, channel_id | _] -> {channel_id, side} end,
        fn [_side | values] -> Repo.load(Message, {columns, values}) end
      )
      |> Map.new(fn
        {{_, 0} = key, older} -> {key, Enum.sort_by(older, & &1.id, :desc)}
        {{_, 1} = key, newer} -> {key, Enum.sort_by(newer, & &1.id, :asc)}
      end)

    Map.new(wanted, fn {channel_id, anchor, limit, floor} ->
      older = Map.get(sides, {channel_id, 0}, [])
      newer = Map.get(sides, {channel_id, 1}, [])
      {items, before?, after?} = window(anchor, limit, older, newer)
      {channel_id, {Enum.map(items, &History.redact(&1, floor)), before?, after?}}
    end)
  end

  # Границы сторон: `{старше чем, сколько, новее чем, сколько}`; 0 — сторона не нужна, 1 — только узнать,
  # есть ли там что-то.
  defp sides(nil, limit), do: {@max_id, limit + 1, @max_id, 0}
  defp sides({:before_id, id}, limit), do: {id, limit + 1, id - 1, 1}
  defp sides({:after_id, id}, limit), do: {id + 1, 1, id, limit + 1}

  defp sides({:around_id, id}, limit) do
    half = div(limit, 2)
    {id, half + 1, id - 1, limit - half + 1}
  end

  defp window(nil, limit, older, _newer),
    do: {older |> Enum.take(limit) |> Enum.reverse(), length(older) > limit, false}

  defp window({:before_id, _}, limit, older, newer),
    do: {older |> Enum.take(limit) |> Enum.reverse(), length(older) > limit, newer != []}

  defp window({:after_id, _}, limit, older, newer),
    do: {Enum.take(newer, limit), older != [], length(newer) > limit}

  defp window({:around_id, _}, limit, older, newer) do
    half = div(limit, 2)

    {(older |> Enum.take(half) |> Enum.reverse()) ++ Enum.take(newer, limit - half),
     length(older) > half, length(newer) > limit - half}
  end

  # Полная проверка канала, включая архивные приватные ветки.
  @doc false
  def inbox_channels(viewer, refs) do
    refs
    |> Enum.map(& &1.channel_id)
    |> Enum.uniq()
    |> Map.new(fn channel ->
      guild =
        with {:ok, id} <- route(channel),
             {:ok, first} <- History.floor(id, viewer, channel) do
          {id, first}
        else
          _ -> nil
        end

      {channel, guild}
    end)
  end

  @doc false
  def inbox_members(channels, user_ids) do
    channels
    |> Map.values()
    |> Enum.uniq()
    |> Enum.reject(&(&1 in [nil, 0]))
    |> guild_members(user_ids)
  end

  defp members(routes, allowed, user_ids) do
    for {channel_id, {:ok, guild_id}} <- routes,
        guild_id != 0,
        match?({:ok, _}, allowed[channel_id]),
        uniq: true do
      guild_id
    end
    |> guild_members(user_ids)
  end

  # Участники сообществ пачки среди людей: по вызову процесса на сообщество.
  defp guild_members(guild_ids, user_ids) do
    Map.new(guild_ids, fn guild_id ->
      case Server.run(guild_id, {__MODULE__, :members_command, [user_ids]}) do
        {:ok, members} -> {guild_id, members}
        {:error, _} -> {guild_id, %{}}
      end
    end)
  end

  defp channel_states([]), do: %{}

  defp channel_states(channel_ids),
    do:
      Repo.all(from s in ChannelState, where: s.channel_id in ^channel_ids)
      |> Map.new(&{&1.channel_id, &1})

  defp empty_state(channel_id),
    do: %ChannelState{channel_id: channel_id, pts: 0, last_message_id: 0}

  defp check_histories(requests) do
    channels = Enum.map(requests, &elem(&1, 0))

    messages =
      requests |> Enum.map(fn {_, _, limit} -> clamp(limit, @history_default, @history_max) end)

    cond do
      length(requests) > @histories_channels ->
        {:error, Error.invalid("requests", "не больше #{@histories_channels} каналов")}

      length(Enum.uniq(channels)) < length(channels) ->
        {:error, Error.invalid("requests", "канал повторяется")}

      Enum.sum(messages) > @histories_messages ->
        {:error, Error.invalid("requests", "не больше #{@histories_messages} сообщений")}

      true ->
        :ok
    end
  end

  defp page(base, nil, limit) do
    rows = Repo.all(from m in base, order_by: [desc: m.id], limit: ^(limit + 1))
    {rows |> Enum.take(limit) |> Enum.reverse(), length(rows) > limit, false}
  end

  defp page(base, {:before_id, id}, limit) do
    rows =
      Repo.all(from m in base, where: m.id < ^id, order_by: [desc: m.id], limit: ^(limit + 1))

    {rows |> Enum.take(limit) |> Enum.reverse(), length(rows) > limit,
     Repo.exists?(from m in base, where: m.id >= ^id)}
  end

  defp page(base, {:after_id, id}, limit) do
    rows = Repo.all(from m in base, where: m.id > ^id, order_by: [asc: m.id], limit: ^(limit + 1))

    {Enum.take(rows, limit), Repo.exists?(from m in base, where: m.id <= ^id),
     length(rows) > limit}
  end

  defp page(base, {:around_id, id}, limit) do
    half = div(limit, 2)

    older =
      Repo.all(from m in base, where: m.id < ^id, order_by: [desc: m.id], limit: ^(half + 1))

    newer =
      Repo.all(
        from m in base, where: m.id >= ^id, order_by: [asc: m.id], limit: ^(limit - half + 1)
      )

    {(older |> Enum.take(half) |> Enum.reverse()) ++ Enum.take(newer, limit - half),
     length(older) > half, length(newer) > limit - half}
  end

  # --- Догонка по pts ---

  @doc """
  Изменения канала после `since_pts`: `{:changes, …}` или `{:too_long, …}`,
  если журнал уже не помнит пропущенного (Р38) или голова ушла дальше
  предела отставания `max_lag` (Р105, 0 — по умолчанию) — тогда клиент
  выбрасывает кеш канала и начинает с последних сообщений.
  """
  def changes(guild_id, viewer, channel_id, since_pts, limit, max_lag \\ 0) do
    limit = clamp(limit, @changes_default, @changes_max)
    max_lag = clamp(max_lag, @lag_default, @lag_max)

    with {:ok, floor} <- History.floor(guild_id, viewer, channel_id) do
      state = channel_state(channel_id)

      cond do
        since_pts >= state.pts ->
          {:ok,
           {:changes,
            Map.merge(
              %{changes: [], pts: state.pts, has_more: false},
              batch(guild_id, channel_id, [], viewer, floor)
            )}}

        # Журнал помнит изменения после горизонта; раньше — уже нет (Р38).
        # Отстал больше предела — последние сообщения быстрее догонки (Р105).
        since_pts < state.horizon_pts or state.pts - since_pts > max_lag ->
          {messages, _older, _newer} =
            page(
              from(m in Message, where: m.channel_id == ^channel_id and m.id >= ^floor),
              nil,
              @too_long_messages
            )

          {:ok, {:too_long, batch(guild_id, channel_id, messages, viewer, floor)}}

        true ->
          rows =
            Repo.all(
              from c in Change,
                where: c.channel_id == ^channel_id and c.pts > ^since_pts,
                order_by: c.pts,
                limit: ^(limit + 1)
            )

          {rows, has_more} = {Enum.take(rows, limit), length(rows) > limit}

          # Сообщение читается текущим, поэтому его изменения в порции — одно
          # и то же: остаётся первое (реакции на популярное сообщение не
          # размножают его в ответе). Первое, а не последнее: новое сообщение
          # остаётся на своём месте среди созданных после него.
          first_upsert =
            rows
            |> Enum.reverse()
            |> Enum.flat_map(fn
              %Change{op: :upsert, pts: pts, message_ids: [id]} -> [{id, pts}]
              _ -> []
            end)
            |> Map.new()

          messages =
            Repo.all(
              from m in Message,
                where:
                  m.channel_id == ^channel_id and m.id >= ^floor and
                    m.id in ^Map.keys(first_upsert)
            )

          batch = batch(guild_id, channel_id, messages, viewer, floor)
          by_id = Map.new(batch.messages, &{&1.id, &1})

          # Изменение, чьё сообщение позже удалено, догонке не нужно:
          # следом в журнале идёт надгробие.
          changes =
            Enum.flat_map(rows, fn
              %Change{op: :upsert, pts: pts, message_ids: [id]} ->
                message = by_id[id]

                if message && first_upsert[id] == pts,
                  do: [{pts, {:upserted, message}}],
                  else: []

              %Change{op: :delete, pts: pts, message_ids: ids} ->
                case Enum.filter(ids, &(&1 >= floor)) do
                  [] -> []
                  visible -> [{pts, {:deleted, visible}}]
                end
            end)

          {:ok,
           {:changes,
            Map.merge(batch, %{changes: changes, pts: List.last(rows).pts, has_more: has_more})}}
      end
    end
  end

  # --- Прочитанное ---

  def ack_read(guild_id, viewer, channel_id, message_id) do
    with {:ok, {member, filter}} <- reader(guild_id, viewer, channel_id) do
      # Авторов, которых человек заблокировал (Р49), функция отметки не считает сама; в личном канале
      # в счёт всё непрочитанное (`all_unread`).
      owner = if guild_id == 0, do: nil, else: guild_id

      view =
        owner
        |> ReadStates.ack!(viewer, channel_id, message_id, member, filter)
        |> Map.put(:guild_id, guild_id)

      # Другим устройствам того же пользователя — ReadStateUpdated с готовыми числами.
      event =
        {:read_state_changed, guild_id, channel_id,
         %{
           last_read: view.last_read_message_id,
           mention_count: view.mention_count,
           unread: view.unread_count
         }}

      event =
        case member do
          %{join_id: join_id} when guild_id == 0 -> {:group_event, channel_id, join_id, event}
          _ -> event
        end

      Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{viewer}", event)

      {:ok, view}
    end
  end

  @doc "Прежние версии сообщения (Р42) — от старых к новым, без текущего текста."
  def revisions(guild_id, viewer, channel_id, message_id) do
    with :ok <- History.authorize(guild_id, viewer, channel_id, message_id) do
      if Repo.exists?(
           from m in Message, where: m.id == ^message_id and m.channel_id == ^channel_id
         ) do
        {:ok,
         Repo.all(from r in Revision, where: r.message_id == ^message_id, order_by: r.created_at)}
      else
        {:error, Error.new(:not_found, "сообщение не найдено")}
      end
    end
  end

  @doc "Прочитанное в канале глазами участника — для шлюза."
  def read_state(guild_id, viewer, channel_id) do
    with {:ok, member} <- access(guild_id, viewer, channel_id, [:view_channel]) do
      {:ok,
       Map.put(ReadStates.view(ReadStates.get(viewer, channel_id, member)), :guild_id, guild_id)}
    end
  end

  # --- Внутреннее ---

  # Права в канале — у писателя; в ответ — участие читателя: участник
  # гильдии или строка участника личного канала.
  # Команда над каналом или веткой: архивную ветку процесс сообщества подгружает на время команды (Р360).
  defp at(guild_id, channel_id, command),
    do: Server.run(guild_id, {Kitsulan.Threads.Commands, :at, [channel_id, command]})

  defp access(0, viewer, channel_id, _permissions),
    do: DirectServer.run(channel_id, {DirectCommands, :access, [viewer]})

  defp access(guild_id, viewer, channel_id, permissions),
    do: at(guild_id, channel_id, {__MODULE__, :access_command, [viewer, channel_id, permissions]})

  # Для пересчёта упоминаний: участие и что отключено (Р45); в личном канале —
  # всё непрочитанное собеседника (Р51).
  defp reader(0, viewer, channel_id) do
    with {:ok, me} <- access(0, viewer, channel_id, []), do: {:ok, {me, %{all_unread: true}}}
  end

  defp reader(guild_id, viewer, channel_id),
    do: at(guild_id, channel_id, {__MODULE__, :reader_command, [viewer, channel_id]})

  # --- Команды процесса сообщества для чтения (`Kitsulan.Command`, Р343) ---

  @doc false
  def access_command(state, viewer, channel_id, permissions) do
    with :ok <- Commands.require_channel(state, viewer, channel_id, permissions) do
      {:ok, state.members[viewer], state, []}
    end
  end

  @doc false
  def reader_command(state, viewer, channel_id) do
    with :ok <- Commands.require_channel(state, viewer, channel_id, [:view_channel]) do
      {:ok, {state.members[viewer], State.mention_filter(state, viewer)}, state, []}
    end
  end

  @doc false
  def channel_checks_command(state, viewer, channel_ids) do
    # Архивных постов нет в памяти. Для карточек проверяем права их форумов
    # одним запросом на пачку. Приватные ветки сюда не попадают.
    missing =
      Enum.reject(
        channel_ids,
        &(Map.has_key?(state.channels, &1) or Map.has_key?(state.threads, &1))
      )

    parents =
      if missing == [] do
        %{}
      else
        Repo.all(
          from t in Kitsulan.Threads.Thread,
            where:
              t.guild_id == ^state.guild.id and t.id in ^missing and t.archived and
                t.kind == :public and is_nil(t.deleted_at),
            select: {t.id, t.parent_id}
        )
        |> Map.new()
      end

    checks =
      Map.new(channel_ids, fn id ->
        parent = parents[id]

        target =
          case state.channels[parent] do
            %{kind: kind} when kind in [:forum, :media] -> parent
            _ -> id
          end

        {id, History.in_channel(state, viewer, target)}
      end)

    {:ok, checks, state, []}
  end

  @doc false
  def members_command(state, user_ids), do: {:ok, Map.take(state.members, user_ids), state, []}

  @doc false
  def people_command(state, messages), do: {:ok, Commands.people(state, messages), state, []}

  # Пачка сообщений вместе с людьми (Р20), ответами и состоянием канала —
  # глазами читателя: его реакции отмечены.
  defp batch(guild_id, channel_id, messages, viewer, floor) do
    messages = messages |> Enum.map(&History.redact(&1, floor)) |> Store.with_reactions(viewer)

    people =
      if guild_id == 0 do
        DirectCommands.batch_people(messages)
      else
        {:ok, people} =
          Server.run(guild_id, {__MODULE__, :people_command, [messages]})

        people
      end

    %{
      messages: messages,
      replies: people.replies,
      users: people.users,
      members: people.members,
      state: visible_state(channel_state(channel_id), floor)
    }
  end

  defp visible_state(%{last_message_id: id} = state, floor) when id < floor,
    do: %{state | last_message_id: 0}

  defp visible_state(state, _), do: state

  defp channel_state(channel_id) do
    Repo.get(ChannelState, channel_id) ||
      %ChannelState{channel_id: channel_id, pts: 0, last_message_id: 0}
  end

  defp clamp(0, default, _max), do: default
  defp clamp(limit, _default, max), do: min(limit, max)
end
