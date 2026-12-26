defmodule Kitsulan.Messages.Search do
  @moduledoc """
  Поиск по сообщениям (Д12, Р156, Р309, Р310) — в Postgres, индексом `pg_search` (BM25 на Tantivy,
  `docs/REVIEW_search_engines.md`).

  - **Где.** Только каналы, где у человека есть `view_channel` и `read_history` (права считает процесс
    сообщества), и его личные каналы; каналы 18+ — по просьбе клиента. Область — канал, сообщество,
    личные, все сообщества или всё.
  - **Слова.** Текст — сообщение, у версии релиза — название, версия, заметки, у пересылки (Р351) — текст
    снимка (`messages_search_text`), в индексе — дважды: русским и английским стеммером. Каждая часть
    каждого слова ищется словоформами или как часть слова в словаре индекса: от трёх букв — где
    угодно в слове (`sunebi` — kitsunebi), короче — с начала (`за` — «загружаем»). Все слова должны
    найтись. Фразы — слова подряд, словоформами.
  - **Фильтры** — как у Fluxer: автор, упоминания, `@everyone`, закреп, что есть в сообщении (файл,
    картинка, видео, звук, стикер, превью, ссылка), хост ссылки, имя и расширение вложения, вид и
    сайт превью, границы по id (даты), каждый — и в исключение. Каналы, автор, `@everyone`,
    закреп, признаки и границы фильтрует сам индекс; упоминания, имя и расширение вложения — тоже
    он, по набору id сообщений из своих таблиц (Р311); хост и превью — проверка строк после него.
  - **Порядок** — по времени или по совпадению (BM25); первые N индекс отбирает сам. Страница до 25,
    общее число — точно до 10 000.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Guilds, Messages, Repo}
  alias Kitsulan.Direct.Commands, as: DirectCommands
  alias Kitsulan.Guilds.Server
  alias Kitsulan.Messages.{Commands, Message, Store}

  @max_total 10_000
  @per_page 25
  @max_text 512
  @max_terms 16
  @max_phrases 8
  @max_list 100
  # С этой длины часть слова ищется где угодно в слове, короче — с начала.
  @min_infix 3

  @type has :: :file | :image | :video | :sound | :sticker | :embed | :link

  @doc """
  Найти сообщения. `request` — поля `SearchMessagesRequest` атомами и списками. Ответ — сообщения с
  людьми, ответами и сообществом каждого канала, общее число и признак, что оно не досчитано.
  """
  @spec search(non_neg_integer(), map()) :: {:ok, map()} | {:error, Error.t()}
  def search(viewer, request) do
    with :ok <- check(request),
         {:ok, channels} <- channels(viewer, request) do
      channels = Map.drop(channels, request.exclude_channel_ids)
      limit = if request.limit in 1..@per_page, do: request.limit, else: @per_page
      offset = (max(request.page, 1) - 1) * limit

      terms = terms(request.text)

      if channels == %{} or offset >= @max_total or terms == :nothing do
        {:ok, empty()}
      else
        query = query(Map.keys(channels), request, terms) |> restrict_history(channels)
        total = count(query)
        messages = query |> offset(^offset) |> limit(^limit) |> Repo.all()

        messages =
          Enum.map(messages, fn m ->
            Messages.History.redact(m, elem(channels[m.channel_id], 1))
          end)

        guilds = Map.new(channels, fn {id, {guild, _}} -> {id, guild} end)
        {:ok, Map.merge(people(viewer, messages, guilds), total)}
      end
    end
  end

  defp empty,
    do: %{
      messages: [],
      replies: %{},
      users: [],
      members: [],
      guilds: %{},
      total: 0,
      capped: false
    }

  defp check(request) do
    lists =
      ~w(channel_ids exclude_channel_ids author_ids exclude_author_ids mention_user_ids
         exclude_mention_user_ids link_hosts exclude_link_hosts filenames exclude_filenames
         extensions exclude_extensions embed_kinds exclude_embed_kinds embed_sites
         exclude_embed_sites)a

    cond do
      Enum.any?([request.author_types, request.exclude_author_types], fn types ->
        length(types) > @max_list or
            Enum.any?(
              types,
              &(&1 not in [
                  :SEARCH_AUTHOR_TYPE_USER,
                  :SEARCH_AUTHOR_TYPE_BOT,
                  :SEARCH_AUTHOR_TYPE_WEBHOOK
                ])
            )
      end) ->
        {:error, Error.invalid("author_types", "Недопустимый список типов автора")}

      String.length(request.text) > @max_text ->
        {:error, Error.invalid("text", "не длиннее #{@max_text} символов")}

      length(request.phrases) > @max_phrases ->
        {:error, Error.invalid("phrases", "не больше #{@max_phrases} фраз")}

      Enum.any?(lists, &(length(Map.fetch!(request, &1)) > @max_list)) ->
        {:error, Error.invalid("request", "списки — не длиннее #{@max_list}")}

      true ->
        :ok
    end
  end

  # --- Где искать: канал → сообщество (0 — личный) ---

  defp channels(viewer, %{scope: :guild} = request),
    do: within(guild(viewer, request.guild_id, request.include_nsfw), request.channel_ids)

  defp channels(viewer, %{scope: :direct} = request),
    do: within({:ok, direct(viewer)}, request.channel_ids)

  defp channels(viewer, %{scope: :guilds} = request),
    do: within({:ok, guilds(viewer, request.include_nsfw)}, request.channel_ids)

  defp channels(viewer, %{scope: :all} = request),
    do:
      within(
        {:ok, Map.merge(guilds(viewer, request.include_nsfw), direct(viewer))},
        request.channel_ids
      )

  # Только названные каналы: каждый — читаемый, иначе отказ.
  defp channels(viewer, %{channel_ids: ids} = request) do
    Enum.reduce_while(Enum.uniq(ids), {:ok, %{}}, fn id, {:ok, acc} ->
      with {:ok, guild_id} <- Messages.route(id),
           {:ok, readable} <- readable(viewer, guild_id, request.include_nsfw),
           true <- Map.has_key?(readable, id) || not_readable(id) do
        {:cont, {:ok, Map.put(acc, id, readable[id])}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp not_readable(_id),
    do: {:error, Error.invalid("channel_ids", "канала нет или его не прочесть")}

  defp readable(viewer, 0, _nsfw), do: {:ok, direct(viewer)}
  defp readable(viewer, guild_id, nsfw), do: guild(viewer, guild_id, nsfw)

  defp within({:ok, channels}, []), do: {:ok, channels}
  defp within({:ok, channels}, ids), do: {:ok, Map.take(channels, ids)}
  defp within(error, _ids), do: error

  defp guild(viewer, guild_id, nsfw) do
    case Server.run(guild_id, {__MODULE__, :searchable_command, [viewer, nsfw]}) do
      {:ok, windows} -> {:ok, Map.new(windows, fn {id, first} -> {id, {guild_id, first}} end)}
      error -> error
    end
  end

  @doc false
  # Команды процесса сообщества (`Kitsulan.Command`): каналы для поиска; люди пачки сообщений.
  def searchable_command(state, viewer, nsfw),
    do: {:ok, Commands.searchable_windows(state, viewer, nsfw), state, []}

  def people_command(state, messages), do: {:ok, Commands.people(state, messages), state, []}

  defp guilds(viewer, nsfw) do
    for guild_id <- Guilds.member_guild_ids(viewer),
        {:ok, channels} <- [guild(viewer, guild_id, nsfw)],
        reduce: %{},
        do: (acc -> Map.merge(acc, channels))
  end

  defp direct(viewer) do
    groups =
      Repo.all(
        from m in "direct_group_members",
          where: m.user_id == ^viewer,
          select: {m.channel_id, m.history_floor}
      )

    Repo.all(from p in "direct_participants", where: p.user_id == ^viewer, select: p.channel_id)
    |> Map.new(&{&1, {0, 0}})
    |> Map.merge(Map.new(groups, fn {id, first} -> {id, {0, first}} end))
  end

  # До подсчёта и пагинации. У разных сообществ разные даты.
  defp restrict_history(query, channels) do
    channels
    |> Enum.group_by(fn {_, {_, first}} -> first end, &elem(&1, 0))
    |> Enum.reduce(query, fn
      {0, _}, q -> q
      {first, ids}, q -> from m in q, where: m.channel_id not in ^ids or m.id >= ^first
    end)
  end

  # --- Запрос ---

  @doc false
  # Страница поиска без смещения — и для `search/2`, и для проверки плана в тестах.
  def query(channel_ids, request), do: query(channel_ids, request, terms(request.text))

  defp query(channel_ids, request, terms),
    do: channel_ids |> filtered(request, terms) |> ordered(request, terms)

  defp filtered(channel_ids, r, terms) do
    from(m in Message, where: m.channel_id in ^channel_ids)
    |> where(^words(terms))
    |> where(^phrases(r.phrases))
    |> where(^index_only(terms, r.phrases))
    |> where(^ids(:author_id, r.author_ids, r.exclude_author_ids))
    |> where(
      ^all_of(
        Enum.map(r.author_types, &author_type/1),
        Enum.map(r.exclude_author_types, &author_type/1),
        :any
      )
    )
    |> where(^mentions(channel_ids, r.mention_user_ids, r.exclude_mention_user_ids))
    |> where(^everyone(r.mention_everyone))
    |> where(^pinned(r.pinned))
    |> where(^all_of(Enum.map(r.has, &has/1), Enum.map(r.exclude_has, &has/1)))
    |> where(^all_of(hosts(r.link_hosts), hosts(r.exclude_link_hosts), :any))
    |> where(
      ^all_of(
        Enum.map(r.filenames, &filename(channel_ids, &1)),
        Enum.map(r.exclude_filenames, &filename(channel_ids, &1))
      )
    )
    |> where(
      ^all_of(
        extensions(channel_ids, r.extensions),
        extensions(channel_ids, r.exclude_extensions),
        :any
      )
    )
    |> where(^embeds("kind", r.embed_kinds, r.exclude_embed_kinds))
    |> where(^embeds("site_name", sites(r.embed_sites), sites(r.exclude_embed_sites)))
    |> where(^bounds(r.min_id, r.max_id))
  end

  # Слова запроса — по пробелам; у слова — его буквенно-цифровые части в нижнем регистре
  # (`modpack-v2.zip` — modpack, v2, zip). Слово без букв и цифр не ищется; запрос только из таких —
  # `:nothing`: искать нечего, и находить всё было бы неправдой.
  defp terms(text) do
    words = text |> String.split(~r/\s+/u, trim: true) |> Enum.uniq() |> Enum.take(@max_terms)

    terms =
      for word <- words,
          tokens = Regex.scan(~r/[\p{L}\p{N}_]+/u, String.downcase(word)) |> List.flatten(),
          tokens != [],
          do: {word, Enum.uniq(tokens)}

    if terms == [] and words != [], do: :nothing, else: terms
  end

  # Каждая часть каждого слова: словоформы (русский или английский стеммер) или часть слова в словаре
  # индекса — от трёх букв где угодно в слове, короче — с начала.
  defp words(:nothing), do: dynamic(false)

  defp words(terms) do
    for {_word, tokens} <- terms, token <- tokens, reduce: dynamic(true) do
      acc -> dynamic(^acc and ^token(token))
    end
  end

  defp token(token) do
    pattern = if String.length(token) >= @min_infix, do: ".*#{token}.*", else: "#{token}.*"

    dynamic(
      [m],
      fragment(
        "messages_search_text(?, ?, ?)::pdb.alias('search_ru') &&& ?",
        m.content,
        m.release,
        m.forward,
        ^token
      ) or
        fragment(
          "messages_search_text(?, ?, ?)::pdb.alias('search_en') &&& ?",
          m.content,
          m.release,
          m.forward,
          ^token
        ) or
        fragment(
          "messages_search_text(?, ?, ?)::pdb.alias('search_ru') @@@ pdb.regex(?)",
          m.content,
          m.release,
          m.forward,
          ^pattern
        )
    )
  end

  # Фраза — слова подряд, словоформами.
  defp phrases(phrases) do
    for phrase <- phrases, String.trim(phrase) != "", reduce: dynamic(true) do
      acc ->
        dynamic(
          [m],
          ^acc and
            (fragment(
               "messages_search_text(?, ?, ?)::pdb.alias('search_ru') ### ?",
               m.content,
               m.release,
               m.forward,
               ^phrase
             ) or
               fragment(
                 "messages_search_text(?, ?, ?)::pdb.alias('search_en') ### ?",
                 m.content,
                 m.release,
                 m.forward,
                 ^phrase
               ))
        )
    end
  end

  # Без слов и фраз поиск — одни фильтры (`has:file`, `from:`): `pdb.all()` ведёт и их через индекс,
  # с первыми N в нём, а не перебором строк области.
  defp index_only(terms, phrases) when terms in [[], :nothing] and phrases == [],
    do: dynamic([m], fragment("? @@@ pdb.all()", m.id))

  defp index_only(_terms, _phrases), do: dynamic(true)

  # Вебхук и новостная подписка имеют отдельную метку в снимке сообщения.
  # Флаг bot у их визуального автора нужен только клиенту.
  defp author_type(:SEARCH_AUTHOR_TYPE_WEBHOOK),
    do: dynamic([m], not is_nil(m.webhook) or not is_nil(m.crosspost))

  defp author_type(:SEARCH_AUTHOR_TYPE_USER),
    do: dynamic([m], not is_nil(m.author_id) and m.author_id not in subquery(bot_ids()))

  defp author_type(:SEARCH_AUTHOR_TYPE_BOT),
    do: dynamic([m], not is_nil(m.author_id) and m.author_id in subquery(bot_ids()))

  defp bot_ids,
    do: from(u in Kitsulan.Identity.User, where: fragment("(? & 2) <> 0", u.flags), select: u.id)

  defp ids(_field, [], []), do: dynamic(true)

  defp ids(field, include, exclude) do
    include =
      if include == [], do: dynamic(true), else: dynamic([m], field(m, ^field) in ^include)

    exclude =
      if exclude == [],
        do: dynamic(true),
        else: dynamic([m], is_nil(field(m, ^field)) or field(m, ^field) not in ^exclude)

    dynamic(^include and ^exclude)
  end

  # Упоминания — строками `message_user_mentions` (Р311). Индекс получает готовый набор id упомянувших
  # сообщений (подзапрос считается один раз, до поиска) и фильтрует у себя: соединение с таблицей лишило бы
  # индекс отбора первых N. Набора id без канала достаточно: id сообщения уникален в пределах инстанса
  # (`docs/contracts/snowflake.md`).
  @mentioned "? = ANY(ARRAY(SELECT u.message_id FROM message_user_mentions u WHERE u.user_id = ANY(?) AND u.channel_id = ANY(?)))"

  defp mentions(channel_ids, include, exclude) do
    channel_ids = Enum.to_list(channel_ids)

    include =
      case include do
        [] ->
          dynamic(true)

        ids ->
          dynamic(
            [m],
            fragment(
              @mentioned,
              m.id,
              type(^ids, {:array, :integer}),
              type(^channel_ids, {:array, :integer})
            )
          )
      end

    exclude =
      if exclude == [],
        do: dynamic(true),
        else:
          dynamic(
            [m],
            not fragment(
              @mentioned,
              m.id,
              type(^exclude, {:array, :integer}),
              type(^channel_ids, {:array, :integer})
            )
          )

    dynamic(^include and ^exclude)
  end

  defp everyone(true), do: dynamic([m], m.mention_everyone)
  defp everyone(_), do: dynamic(true)

  defp pinned(true), do: dynamic([m], m.is_pinned)
  defp pinned(false), do: dynamic([m], not m.is_pinned)
  defp pinned(nil), do: dynamic(true)

  # Включённые — все (`:all`) или хоть одно (`:any`) из условий; исключённые — ни одного.
  defp all_of(include, exclude, mode \\ :all) do
    include =
      case {include, mode} do
        {[], _} -> dynamic(true)
        {list, :all} -> Enum.reduce(list, dynamic(true), &dynamic(^&2 and ^&1))
        {[first | rest], :any} -> Enum.reduce(rest, first, &dynamic(^&2 or ^&1))
      end

    Enum.reduce(exclude, include, &dynamic(^&2 and not (^&1)))
  end

  # Признаки — вычисляемые колонки (миграция Р310): индекс фильтрует по ним у себя.
  @has %{
    file: :has_file,
    image: :has_image,
    video: :has_video,
    sound: :has_sound,
    sticker: :has_sticker,
    embed: :has_embed,
    link: :has_link
  }

  defp has(kind), do: dynamic([m], field(m, ^Map.fetch!(@has, kind)))

  # Имя и расширение файла — по строкам `message_attachments` (Р311), набором id сообщений для индекса,
  # как упоминания: соединение с таблицей лишило бы индекс отбора первых N.
  defp filename(channel_ids, part) do
    dynamic(
      [m],
      fragment(
        "? = ANY(ARRAY(SELECT a.message_id FROM message_attachments a WHERE a.channel_id = ANY(?) AND a.name ILIKE ?))",
        m.id,
        type(^Enum.to_list(channel_ids), {:array, :integer}),
        ^contains(part)
      )
    )
  end

  defp contains(text), do: "%" <> String.replace(text, ["\\", "%", "_"], &("\\" <> &1)) <> "%"

  # Хост и его поддомены после `http(s)://`; не похожее на имя хоста — пропускается.
  defp hosts(hosts) do
    for host <- hosts,
        host = host |> String.trim() |> String.downcase(),
        host =~ ~r/\A[a-z0-9][a-z0-9.-]*\z/ do
      pattern =
        "https?://([^/[:space:]]*\\.)?" <>
          String.replace(host, ".", "\\.") <> "([/:?#[:space:]]|$)"

      dynamic([m], fragment("? ~* ?", m.content, ^pattern))
    end
  end

  defp extensions(channel_ids, extensions) do
    for ext <- extensions,
        ext = ext |> String.trim() |> String.trim_leading(".") |> String.downcase(),
        ext =~ ~r/\A[a-z0-9]+\z/ do
      dynamic(
        [m],
        fragment(
          "? = ANY(ARRAY(SELECT a.message_id FROM message_attachments a WHERE a.channel_id = ANY(?) AND lower(a.name) LIKE ?))",
          m.id,
          type(^Enum.to_list(channel_ids), {:array, :integer}),
          ^("%." <> ext)
        )
      )
    end
  end

  # Превью с полем `key` из списка: хоть одно — у включённых, ни одного — у исключённых. Сайт
  # сравнивается без учёта регистра.
  defp embeds(_key, [], []), do: dynamic(true)

  defp embeds(key, include, exclude) do
    include = if include == [], do: dynamic(true), else: embed_in(key, include)
    exclude = if exclude == [], do: dynamic(true), else: dynamic(not (^embed_in(key, exclude)))
    dynamic(^include and ^exclude)
  end

  defp embed_in(key, values) do
    dynamic(
      [m],
      fragment(
        "EXISTS (SELECT 1 FROM jsonb_array_elements(?) e WHERE lower(e->>?) = ANY(?))",
        m.embeds,
        ^key,
        ^values
      )
    )
  end

  defp sites(sites),
    do:
      for(site <- sites, site = site |> String.trim() |> String.downcase(), site != "", do: site)

  defp bounds(min, max) do
    min = if min > 0, do: dynamic([m], m.id > ^min), else: dynamic(true)
    max = if max > 0, do: dynamic([m], m.id < ^max), else: dynamic(true)
    dynamic(^min and ^max)
  end

  # По совпадению — оценка BM25 индекса (`pdb.score`), при равенстве — новые; без слов и фраз — по
  # времени.
  defp ordered(query, %{sort: :relevance} = r, terms)
       when terms not in [[], :nothing] or r.phrases != [],
       do: order_by(query, [m], desc: fragment("pdb.score(?)", m.id), desc: m.id)

  defp ordered(query, %{ascending: true}, _terms), do: order_by(query, [m], asc: m.id)
  defp ordered(query, _request, _terms), do: order_by(query, [m], desc: m.id)

  defp count(query) do
    found =
      Repo.one(
        from s in subquery(query |> select([m], m.id) |> limit(^(@max_total + 1))),
          select: count()
      )

    %{total: min(found, @max_total), capped: found > @max_total}
  end

  # Люди и ответы — как у истории: участники — по сообществу своего канала.
  defp people(viewer, messages, channels) do
    messages = Store.with_reactions(messages, viewer)

    batches =
      messages
      |> Enum.group_by(&Map.fetch!(channels, &1.channel_id))
      |> Enum.map(fn
        {0, batch} ->
          DirectCommands.batch_people(batch)

        {guild_id, batch} ->
          case Server.run(guild_id, {__MODULE__, :people_command, [batch]}) do
            {:ok, people} -> people
            _ -> %{users: [], members: [], replies: %{}}
          end
      end)

    %{
      messages: messages,
      replies: batches |> Enum.map(& &1.replies) |> Enum.reduce(%{}, &Map.merge/2),
      users: batches |> Enum.flat_map(& &1.users) |> Enum.uniq_by(& &1.id),
      members: Enum.flat_map(batches, & &1.members),
      guilds: channels
    }
  end
end
