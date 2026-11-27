defmodule Kitsulan.Home.Page do
  @moduledoc """
  Проверка страницы главной перед записью (Ш5.4а, Р116, Р121): пределы,
  адреса ссылок, закреплённые сообщества, встроенные страницы (Ш5.4б, Р118),
  id новых блоков и объявления.
  Страница — `home.v1.HomePage` как есть: ядро не раскладывает её по
  таблицам, клиенту уходит та же структура.
  """

  alias Kitsulan.{Error, Guilds, Snowflake}
  alias Kitsulan.Home.V1

  @max_bytes 64 * 1024
  @max_blocks 50
  @max_text 4_000
  @max_links 20
  @max_link_title 100
  @max_url 2_000
  @max_communities 25
  @max_notice 300
  @max_embeds 5
  @max_embed_title 100
  @embed_heights 240..1_600
  @default_embed_height 720

  def max_bytes, do: @max_bytes

  @doc """
  Проверить страницу, которую прислал `actor`: закреплять можно только свои
  сообщества этого инстанса, встраивать — только страницы не с `own_host`,
  домена инстанса. Возвращает страницу с выданными id и умолчаниями ширины,
  аудитории и высоты рамки.
  """
  @spec check(V1.HomePage.t(), non_neg_integer(), String.t()) ::
          {:ok, V1.HomePage.t()} | {:error, Error.t()}
  def check(%V1.HomePage{} = page, actor_id, own_host) do
    with :ok <-
           count(
             page.blocks,
             @max_blocks,
             "blocks",
             "блоков на главной — не больше #{@max_blocks}"
           ),
         {:ok, blocks} <- blocks(page.blocks),
         :ok <- communities(blocks, actor_id),
         :ok <- embeds(blocks, own_host),
         {:ok, notice} <- notice(page.notice) do
      page = %V1.HomePage{page | blocks: blocks, notice: notice}

      if byte_size(V1.HomePage.encode(page)) <= @max_bytes,
        do: {:ok, page},
        else: {:error, Error.invalid("page", "главная больше #{div(@max_bytes, 1024)} КиБ")}
    end
  end

  defp blocks(blocks) do
    blocks
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn {block, index}, {:ok, acc, ids} ->
      field = "blocks[#{index}]"

      with {:ok, block} <- block(block, field),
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

  defp block(%V1.HomeBlock{kind: nil}, field),
    do: {:error, Error.invalid(field, "у блока нет содержимого")}

  defp block(%V1.HomeBlock{} = block, field) do
    with :ok <- kind(block.kind, field) do
      {:ok,
       %V1.HomeBlock{
         block
         | id: if(block.id == 0, do: Snowflake.next_id(), else: block.id),
           kind: kind_defaults(block.kind),
           width: default(block.width, :HOME_BLOCK_WIDTH_UNSPECIFIED, :HOME_BLOCK_WIDTH_FULL),
           audience: default(block.audience, :HOME_AUDIENCE_UNSPECIFIED, :HOME_AUDIENCE_EVERYONE)
       }}
    end
  end

  defp kind({:text, %V1.HomeText{markdown: markdown}}, field) do
    if String.length(markdown) <= @max_text,
      do: :ok,
      else: {:error, Error.invalid("#{field}.text", "текст — не больше #{@max_text} символов")}
  end

  defp kind({:links, %V1.HomeLinks{links: links}}, field) do
    with :ok <- count(links, @max_links, "#{field}.links", "ссылок — не больше #{@max_links}") do
      links
      |> Enum.with_index()
      |> Enum.find_value(:ok, fn {link, index} -> link_error(link, "#{field}.links[#{index}]") end)
    end
  end

  defp kind({:communities, %V1.HomeCommunities{communities: refs}}, field) do
    refs
    |> Enum.with_index()
    |> Enum.find_value(:ok, fn {ref, index} ->
      ref_error(ref, "#{field}.communities[#{index}]")
    end)
  end

  defp kind({:embed, %V1.HomeEmbed{} = embed}, field) do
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

  defp kind_defaults({:embed, %V1.HomeEmbed{} = embed}) do
    height = if embed.height == 0, do: @default_embed_height, else: embed.height
    {:embed, %V1.HomeEmbed{embed | title: String.trim(embed.title), height: height}}
  end

  defp kind_defaults(kind), do: kind

  defp link_error(%V1.HomeLink{title: title, url: url}, field) do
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

  # Встроенных страниц — не больше 5 (память клиента, Р64); с домена инстанса
  # — нельзя: рамка с тем же origin вышла бы из песочницы. Поддомен — можно,
  # это другой origin (`docs/REVIEW_home_page.md` § 4.4).
  defp embeds(blocks, own_host) do
    embeds =
      for {%V1.HomeBlock{kind: {:embed, embed}}, index} <- Enum.with_index(blocks),
          do: {embed, index}

    own_host = String.downcase(own_host)

    if length(embeds) > @max_embeds do
      {:error, Error.invalid("blocks", "встроенных страниц — не больше #{@max_embeds}")}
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
  defp ref_error(%V1.CommunityRef{instance_key: key}, field) when key != "",
    do: {:error, Error.invalid("#{field}.instance_key", "сообщества других инстансов — позже")}

  defp ref_error(%V1.CommunityRef{guild_id: 0}, field),
    do: {:error, Error.invalid("#{field}.guild_id", "нет id сообщества")}

  defp ref_error(%V1.CommunityRef{}, _field), do: nil

  # Всего на странице — не больше 25; закрепить можно только сообщество, где
  # состоит сам администратор (решение к Ш5.4а).
  defp communities(blocks, actor_id) do
    pinned = pinned_ids(%V1.HomePage{blocks: blocks})
    mine = MapSet.new(Guilds.member_guild_ids(actor_id))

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
  @spec pinned_ids(V1.HomePage.t()) :: [non_neg_integer()]
  def pinned_ids(%V1.HomePage{blocks: blocks}) do
    for(
      %V1.HomeBlock{kind: {:communities, %V1.HomeCommunities{communities: refs}}} <- blocks,
      %V1.CommunityRef{instance_key: "", guild_id: id} <- refs,
      do: id
    )
    |> Enum.uniq()
  end

  defp notice(nil), do: {:ok, nil}

  defp notice(%V1.HomeNotice{} = notice) do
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
        {:ok, %V1.HomeNotice{notice | id: id, text: text}}
    end
  end

  defp count(list, max, _field, _message) when length(list) <= max, do: :ok
  defp count(_list, _max, field, message), do: {:error, Error.invalid(field, message)}

  defp unique(id, ids, field) do
    if MapSet.member?(ids, id),
      do: {:error, Error.invalid("#{field}.id", "id блока повторяется")},
      else: :ok
  end

  defp default(value, unspecified, fallback) when value == unspecified, do: fallback
  defp default(value, _unspecified, _fallback), do: value
end
