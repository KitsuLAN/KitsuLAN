defmodule Kitsulan.Pages do
  @moduledoc """
  Проверка страницы из блоков (`page.v1.Page`, Р170) перед записью — главной
  инстанса (Ш5.4а–б) и лобби сообщества (Ш5.4в2). Правила по месту:

  * главная — текст, ссылки, закреплённые сообщества, встроенные страницы;
    срочное объявление; аудитория «новичкам»; 64 КиБ, 50 блоков,
    5 встроенных страниц;
  * лобби — текст, ссылки, встроенные страницы, живые каналы, участники;
    без объявления; аудитория — только «всем» (Р172); 16 КиБ, 20 блоков,
    3 встроенные страницы: при входе с нуля `Synced` несёт лобби всех
    сообществ человека.

  Страница хранится как есть: ядро не раскладывает её по таблицам, клиенту
  уходит та же структура.
  """

  alias Kitsulan.{Error, Guilds, Snowflake}
  alias Kitsulan.Page.V1, as: P

  @places %{
    home: %{
      max_bytes: 64 * 1024,
      max_blocks: 50,
      max_embeds: 5,
      kinds: [:text, :links, :communities, :embed],
      notice?: true,
      newcomers?: true
    },
    lobby: %{
      max_bytes: 16 * 1024,
      max_blocks: 20,
      max_embeds: 3,
      kinds: [:text, :links, :embed, :live_channels, :members],
      notice?: false,
      newcomers?: false
    }
  }

  @max_text 4_000
  @max_links 20
  @max_link_title 100
  @max_url 2_000
  @max_communities 25
  @max_notice 300
  @max_embed_title 100
  @embed_heights 240..1_600
  @default_embed_height 720
  @live_limits 1..10
  @default_live_limit 5

  @type place :: :home | :lobby

  @doc """
  Проверить страницу места. `opts`:

  * `:own_host` — домен инстанса: встраивать страницы с него нельзя (Р118);
  * `:actor_id` — для главной: закреплять можно только свои сообщества этого
    инстанса.

  Возвращает страницу с выданными id и умолчаниями ширины, аудитории, высоты
  рамки и числа живых каналов.
  """
  @spec check(P.Page.t(), place(), keyword()) :: {:ok, P.Page.t()} | {:error, Error.t()}
  def check(%P.Page{} = page, place, opts) do
    rules = Map.fetch!(@places, place)

    with :ok <-
           count(
             page.blocks,
             rules.max_blocks,
             "blocks",
             "блоков — не больше #{rules.max_blocks}"
           ),
         {:ok, blocks} <- blocks(page.blocks, rules),
         :ok <- communities(blocks, place, opts),
         :ok <- embeds(blocks, rules, Keyword.fetch!(opts, :own_host)),
         {:ok, notice} <- notice(page.notice, rules) do
      page = %P.Page{page | blocks: blocks, notice: notice}

      if byte_size(P.Page.encode(page)) <= rules.max_bytes,
        do: {:ok, page},
        else: {:error, Error.invalid("page", "страница больше #{div(rules.max_bytes, 1024)} КиБ")}
    end
  end

  defp blocks(blocks, rules) do
    blocks
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn {block, index}, {:ok, acc, ids} ->
      field = "blocks[#{index}]"

      with {:ok, block} <- block(block, field, rules),
           :ok <- unique(block.id, ids, field) do
        {:cont, {:ok, [block | acc], MapSet.put(ids, block.id)}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, blocks, _ids} -> {:ok, Enum.reverse(blocks)}
      error -> error
    end
  end

  defp block(%P.Block{kind: nil}, field, _rules),
    do: {:error, Error.invalid(field, "у блока нет содержимого")}

  defp block(%P.Block{kind: {kind, _}} = block, field, rules) do
    audience = default(block.audience, :AUDIENCE_UNSPECIFIED, :AUDIENCE_EVERYONE)

    cond do
      kind not in rules.kinds ->
        {:error, Error.invalid("#{field}.#{kind}", "такой блок здесь не ставится")}

      audience == :AUDIENCE_NEWCOMERS and not rules.newcomers? ->
        {:error, Error.invalid("#{field}.audience", "здесь блоки видны всем")}

      true ->
        with :ok <- kind(block.kind, field) do
          {:ok,
           %P.Block{
             block
             | id: if(block.id == 0, do: Snowflake.next_id(), else: block.id),
               kind: kind_defaults(block.kind),
               width: default(block.width, :BLOCK_WIDTH_UNSPECIFIED, :BLOCK_WIDTH_FULL),
               audience: audience
           }}
        end
    end
  end

  defp kind({:text, %P.TextBlock{markdown: markdown}}, field) do
    if String.length(markdown) <= @max_text,
      do: :ok,
      else: {:error, Error.invalid("#{field}.text", "текст — не больше #{@max_text} символов")}
  end

  defp kind({:links, %P.LinksBlock{links: links}}, field) do
    with :ok <- count(links, @max_links, "#{field}.links", "ссылок — не больше #{@max_links}") do
      links
      |> Enum.with_index()
      |> Enum.find_value(:ok, fn {link, index} -> link_error(link, "#{field}.links[#{index}]") end)
    end
  end

  defp kind({:communities, %P.CommunitiesBlock{communities: refs}}, field) do
    refs
    |> Enum.with_index()
    |> Enum.find_value(:ok, fn {ref, index} ->
      ref_error(ref, "#{field}.communities[#{index}]")
    end)
  end

  defp kind({:embed, %P.EmbedBlock{} = embed}, field) do
    cond do
      String.length(embed.url) > @max_url or not embed_url?(embed.url) ->
        {:error,
         Error.invalid("#{field}.embed.url", "адрес встроенной страницы — https, без пароля")}

      String.length(String.trim(embed.title)) > @max_embed_title ->
        {:error,
         Error.invalid("#{field}.embed.title", "подпись — не больше #{@max_embed_title} символов")}

      embed.height != 0 and embed.height not in @embed_heights ->
        {:error,
         Error.invalid(
           "#{field}.embed.height",
           "высота рамки — от #{@embed_heights.first} до #{@embed_heights.last} пикселей"
         )}

      true ->
        :ok
    end
  end

  defp kind({:live_channels, %P.LiveChannelsBlock{limit: limit}}, field) do
    if limit == 0 or limit in @live_limits,
      do: :ok,
      else:
        {:error,
         Error.invalid(
           "#{field}.live_channels.limit",
           "живых каналов — от #{@live_limits.first} до #{@live_limits.last}"
         )}
  end

  defp kind({:members, %P.MembersBlock{}}, _field), do: :ok

  defp kind_defaults({:embed, %P.EmbedBlock{} = embed}) do
    height = if embed.height == 0, do: @default_embed_height, else: embed.height
    {:embed, %P.EmbedBlock{embed | title: String.trim(embed.title), height: height}}
  end

  defp kind_defaults({:live_channels, %P.LiveChannelsBlock{limit: 0} = block}),
    do: {:live_channels, %P.LiveChannelsBlock{block | limit: @default_live_limit}}

  defp kind_defaults(kind), do: kind

  defp link_error(%P.Link{title: title, url: url}, field) do
    title_length = title |> String.trim() |> String.length()

    cond do
      title_length not in 1..@max_link_title ->
        {:error,
         Error.invalid("#{field}.title", "подпись ссылки — от 1 до #{@max_link_title} символов")}

      String.length(url) > @max_url or not web_url?(url) ->
        {:error, Error.invalid("#{field}.url", "адрес ссылки — http или https")}

      true ->
        nil
    end
  end

  defp web_url?(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host}
      when scheme in ["http", "https"] and host not in [nil, ""] ->
        true

      _ ->
        false
    end
  end

  # Песочница с `allow-same-origin` безопасна только для чужого origin (Р118);
  # имя и пароль в адресе — приём фишинга, домен в них прячется.
  defp embed_url?(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host, userinfo: nil} when host not in [nil, ""] -> true
      _ -> false
    end
  end

  # Встроенных страниц — не больше предела места (память клиента, Р64); с
  # домена инстанса — нельзя: рамка с тем же origin вышла бы из песочницы.
  # Поддомен — можно, это другой origin (`docs/REVIEW_home_page.md` § 4.4).
  defp embeds(blocks, rules, own_host) do
    embeds =
      for {%P.Block{kind: {:embed, embed}}, index} <- Enum.with_index(blocks),
          do: {embed, index}

    own_host = String.downcase(own_host)

    if length(embeds) > rules.max_embeds do
      {:error, Error.invalid("blocks", "встроенных страниц — не больше #{rules.max_embeds}")}
    else
      Enum.find_value(embeds, :ok, fn {embed, index} ->
        if String.downcase(URI.parse(embed.url).host) == own_host,
          do:
            {:error,
             Error.invalid(
               "blocks[#{index}].embed.url",
               "встроенная страница — с чужого домена, не с домена инстанса"
             )}
      end)
    end
  end

  # Сообщества других инстансов — веха 2 (Р95, Р121): контракт их уже несёт.
  defp ref_error(%P.CommunityRef{instance_key: key}, field) when key != "",
    do: {:error, Error.invalid("#{field}.instance_key", "сообщества других инстансов — позже")}

  defp ref_error(%P.CommunityRef{guild_id: 0}, field),
    do: {:error, Error.invalid("#{field}.guild_id", "нет id сообщества")}

  defp ref_error(%P.CommunityRef{}, _field), do: nil

  # Закрепы — только на главной (блок вне главной отклонён раньше). Всего на
  # странице — не больше 25; закрепить можно только сообщество, где состоит
  # сам администратор (решение к Ш5.4а).
  defp communities(_blocks, :lobby, _opts), do: :ok

  defp communities(blocks, :home, opts) do
    pinned = pinned_ids(%P.Page{blocks: blocks})
    mine = MapSet.new(Guilds.member_guild_ids(Keyword.fetch!(opts, :actor_id)))

    cond do
      length(pinned) > @max_communities ->
        {:error,
         Error.invalid("blocks", "закреплённых сообществ — не больше #{@max_communities}")}

      Enum.any?(pinned, &(not MapSet.member?(mine, &1))) ->
        {:error, Error.invalid("blocks", "закрепить можно только сообщество, где вы состоите")}

      true ->
        :ok
    end
  end

  @doc "Id закреплённых сообществ этого инстанса — по порядку страницы, без повторов."
  @spec pinned_ids(P.Page.t()) :: [non_neg_integer()]
  def pinned_ids(%P.Page{blocks: blocks}) do
    for(
      %P.Block{kind: {:communities, %P.CommunitiesBlock{communities: refs}}} <- blocks,
      %P.CommunityRef{instance_key: "", guild_id: id} <- refs,
      do: id
    )
    |> Enum.uniq()
  end

  defp notice(nil, _rules), do: {:ok, nil}

  defp notice(%P.Notice{}, %{notice?: false}),
    do: {:error, Error.invalid("notice", "срочное объявление — только у главной")}

  defp notice(%P.Notice{} = notice, _rules) do
    text = String.trim(notice.text)

    cond do
      String.length(text) not in 1..@max_notice ->
        {:error, Error.invalid("notice.text", "объявление — от 1 до #{@max_notice} символов")}

      notice.starts_at_ms < 0 or notice.ends_at_ms < 0 ->
        {:error, Error.invalid("notice", "время показа — не раньше 1970 года")}

      notice.ends_at_ms > 0 and notice.ends_at_ms <= notice.starts_at_ms ->
        {:error, Error.invalid("notice.ends_at_ms", "конец показа — позже начала")}

      true ->
        id = if notice.id == 0, do: Snowflake.next_id(), else: notice.id
        {:ok, %P.Notice{notice | id: id, text: text}}
    end
  end

  defp count(list, max, _field, _message) when length(list) <= max, do: :ok

  defp count(_list, max, field, message),
    do: {:error, Error.invalid(field, message, reason: :too_many, params: %{max: max})}

  defp unique(id, ids, field) do
    if MapSet.member?(ids, id),
      do: {:error, Error.invalid("#{field}.id", "id блока повторяется")},
      else: :ok
  end

  defp default(value, unspecified, fallback) when value == unspecified, do: fallback
  defp default(value, _unspecified, _fallback), do: value
end
