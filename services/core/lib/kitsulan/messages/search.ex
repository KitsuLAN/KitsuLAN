defmodule Kitsulan.Messages.Search do
  @moduledoc """
  Поиск по сообщениям (Д12, Р156, Р309) — в Postgres, без внешнего движка.

  - **Где.** Только каналы, где у человека есть `view_channel` и `read_history` (права считает процесс
    сообщества), и его личные каналы; каналы 18+ — по просьбе клиента. Область — канал, сообщество,
    личные, все сообщества или всё.
  - **Слова.** Колонка `messages.search` — `tsvector` конфигурации `russian`: кириллица — русским
    стеммером, латиница — английским, у версии релиза — и название, версия, заметки. Каждое слово
    запроса ищется словоформами и с начала слова (`загру` — «загружаем»), а от трёх букв — ещё и как
    часть текста по триграммам `pg_trgm` (`sunebi` — kitsunebi, `v2` в `modpack-v2.zip` — как
    `modpack-v2.zip` целиком). Все слова должны найтись; стоп-слова словаря («на», «и», «the») в
    колонке не хранятся — от трёх букв они ищутся только частью текста, короче — не ищутся. Фразы —
    слова подряд, словоформами.
  - **Фильтры** — как у Fluxer: автор, упоминания, `@everyone`, закреп, что есть в сообщении (файл,
    картинка, видео, звук, стикер, превью, ссылка), хост ссылки, имя и расширение вложения, вид и
    сайт превью, границы по id (даты), каждый — и в исключение.
  - **Порядок** — по времени или по совпадению (`ts_rank`); страница до 25, общее число — точно до
    10 000.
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

      if channels == %{} or offset >= @max_total do
        {:ok, empty()}
      else
        terms = terms(request.text)
        query = filtered(Map.keys(channels), request, terms)
        total = count(query)

        messages =
          query |> ordered(request, terms) |> offset(^offset) |> limit(^limit) |> Repo.all()

        {:ok, Map.merge(people(viewer, messages, channels), total)}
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
        {:cont, {:ok, Map.put(acc, id, guild_id)}}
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
    case Server.run(guild_id, fn state ->
           {:ok, Commands.searchable_channels(state, viewer, nsfw), state, []}
         end) do
      {:ok, ids} -> {:ok, Map.new(ids, &{&1, guild_id})}
      error -> error
    end
  end

  defp guilds(viewer, nsfw) do
    for guild_id <- Guilds.member_guild_ids(viewer),
        {:ok, channels} <- [guild(viewer, guild_id, nsfw)],
        reduce: %{},
        do: (acc -> Map.merge(acc, channels))
  end

  defp direct(viewer) do
    Repo.all(from p in "direct_participants", where: p.user_id == ^viewer, select: p.channel_id)
    |> Map.new(&{&1, 0})
  end

  # --- Запрос ---

  defp filtered(channel_ids, r, terms) do
    from(m in Message, where: m.channel_id in ^channel_ids)
    |> where(^words(terms))
    |> where(^phrases(r.phrases))
    |> where(^ids(:author_id, r.author_ids, r.exclude_author_ids))
    |> where(^mentions(r.mention_user_ids, r.exclude_mention_user_ids))
    |> where(^everyone(r.mention_everyone))
    |> where(^pinned(r.pinned))
    |> where(^all_of(Enum.map(r.has, &has/1), Enum.map(r.exclude_has, &has/1)))
    |> where(^all_of(hosts(r.link_hosts), hosts(r.exclude_link_hosts), :any))
    |> where(
      ^all_of(Enum.map(r.filenames, &filename/1), Enum.map(r.exclude_filenames, &filename/1))
    )
    |> where(^all_of(extensions(r.extensions), extensions(r.exclude_extensions), :any))
    |> where(^embeds("kind", r.embed_kinds, r.exclude_embed_kinds))
    |> where(^embeds("site_name", sites(r.embed_sites), sites(r.exclude_embed_sites)))
    |> where(^bounds(r.min_id, r.max_id))
  end

  # Слова запроса и их буквенно-цифровые части без стоп-слов словаря (`на`, `и`, `the`): в колонке
  # `search` их нет, и слово из одного стоп-слова иначе не нашло бы ничего.
  defp terms(text) do
    terms =
      text
      |> String.split(~r/\s+/u, trim: true)
      |> Enum.uniq()
      |> Enum.take(@max_terms)
      |> Enum.map(&{&1, Regex.scan(~r/[\p{L}\p{N}_]+/u, &1) |> List.flatten()})

    stop = stop_words(terms |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq())

    Enum.map(terms, fn {term, tokens} ->
      {term, Enum.reject(tokens, &MapSet.member?(stop, &1))}
    end)
  end

  defp stop_words([]), do: MapSet.new()

  defp stop_words(tokens) do
    "SELECT t FROM unnest($1::text[]) t WHERE length(to_tsvector('russian', t)) = 0"
    |> Repo.query!([tokens])
    |> Map.fetch!(:rows)
    |> List.flatten()
    |> MapSet.new()
  end

  # Каждое слово — словоформами и с начала слова; от трёх букв — ещё и частью текста. Короткое
  # стоп-слово не ищется вовсе.
  defp words(terms) do
    Enum.reduce(terms, dynamic(true), fn {term, tokens}, acc ->
      fts = if tokens != [], do: prefix_query(tokens)

      match =
        case {fts, String.length(term) >= @min_infix} do
          {nil, false} ->
            nil

          {nil, true} ->
            dynamic([m], ilike(m.content, ^contains(term)))

          {fts, false} ->
            dynamic([m], fragment("? @@ to_tsquery('russian', ?)", m.search, ^fts))

          {fts, true} ->
            dynamic(
              [m],
              fragment("? @@ to_tsquery('russian', ?)", m.search, ^fts) or
                ilike(m.content, ^contains(term))
            )
        end

      if match, do: dynamic(^acc and ^match), else: acc
    end)
  end

  # Буквы и цифры — в кавычках с `:*`: в `to_tsquery` их нечем сломать.
  defp prefix_query(tokens), do: Enum.map_join(tokens, " & ", &"'#{&1}':*")

  defp contains(text), do: "%" <> escape_like(text) <> "%"

  defp escape_like(text), do: String.replace(text, ["\\", "%", "_"], &("\\" <> &1))

  defp phrases(phrases) do
    Enum.reduce(phrases, dynamic(true), fn phrase, acc ->
      dynamic(
        [m],
        ^acc and fragment("? @@ phraseto_tsquery('russian', ?)", m.search, ^phrase)
      )
    end)
  end

  defp ids(_field, [], []), do: dynamic(true)

  defp ids(field, include, exclude) do
    include =
      if include == [], do: dynamic(true), else: dynamic([m], field(m, ^field) in ^include)

    exclude =
      if exclude == [], do: dynamic(true), else: dynamic([m], field(m, ^field) not in ^exclude)

    dynamic(^include and ^exclude)
  end

  defp mentions(include, exclude) do
    include =
      if include == [],
        do: dynamic(true),
        else: dynamic([m], fragment("? && ?::bigint[]", m.mention_user_ids, ^include))

    exclude =
      if exclude == [],
        do: dynamic(true),
        else: dynamic([m], not fragment("? && ?::bigint[]", m.mention_user_ids, ^exclude))

    dynamic(^include and ^exclude)
  end

  defp everyone(true), do: dynamic([m], m.mention_everyone)
  defp everyone(_), do: dynamic(true)

  defp pinned(true), do: dynamic([m], not is_nil(m.pinned_at))
  defp pinned(false), do: dynamic([m], is_nil(m.pinned_at))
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

  defp has(:file), do: dynamic([m], fragment("cardinality(?) > 0", m.attachments))
  defp has(:image), do: mime("image/%")
  defp has(:video), do: mime("video/%")
  defp has(:sound), do: mime("audio/%")
  defp has(:sticker), do: dynamic([m], fragment("cardinality(?) > 0", m.stickers))
  defp has(:embed), do: dynamic([m], fragment("cardinality(?) > 0", m.embeds))

  # `\\?` — знак вопроса в тексте фрагмента, не место параметра.
  defp has(:link), do: dynamic([m], fragment("? ~* 'https\\?://'", m.content))

  defp mime(pattern) do
    dynamic(
      [m],
      fragment(
        "EXISTS (SELECT 1 FROM unnest(?) a WHERE a->>'mime' LIKE ?)",
        m.attachments,
        ^pattern
      )
    )
  end

  defp filename(part) do
    dynamic(
      [m],
      fragment(
        "EXISTS (SELECT 1 FROM unnest(?) a WHERE a->>'name' ILIKE ?)",
        m.attachments,
        ^contains(part)
      )
    )
  end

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

  defp extensions(extensions) do
    for ext <- extensions,
        ext = ext |> String.trim() |> String.trim_leading(".") |> String.downcase(),
        ext =~ ~r/\A[a-z0-9]+\z/ do
      dynamic(
        [m],
        fragment(
          "EXISTS (SELECT 1 FROM unnest(?) a WHERE lower(a->>'name') LIKE ?)",
          m.attachments,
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
        "EXISTS (SELECT 1 FROM unnest(?) e WHERE lower(e->>?) = ANY(?))",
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

  defp ordered(query, %{sort: :relevance}, terms) do
    tokens = terms |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq()

    if tokens == [] do
      order_by(query, [m], desc: m.id)
    else
      ranked = Enum.map_join(tokens, " | ", &"'#{&1}':*")

      order_by(query, [m],
        desc: fragment("ts_rank(?, to_tsquery('russian', ?))", m.search, ^ranked),
        desc: m.id
      )
    end
  end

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
          case Server.run(guild_id, fn state ->
                 {:ok, Commands.people(state, batch), state, []}
               end) do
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
