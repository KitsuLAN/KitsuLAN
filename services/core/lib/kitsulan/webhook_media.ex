defmodule Kitsulan.WebhookMedia do
  @moduledoc "Р410. Разрешённые поля карточек и подготовка файлов до команды публикации."
  alias Kitsulan.{Files, Instance, Repo, ShortLinks}
  alias Kitsulan.Messages.{Embeds, Store}

  def parse(body, uploads) do
    files = metadata!(list(body, "attachments", 10), uploads)
    names = Enum.map(files, & &1.name)
    cards = Enum.map(list(body, "embeds", 10), &card/1)

    for card <- cards, key <- Embeds.image_keys(), "attachment://" <> name <- [card[key]] do
      if name not in names or String.starts_with?(name, "SPOILER_"), do: throw(:invalid)
    end

    if Enum.sum(Enum.map(cards, &length_of/1)) > 6000, do: throw(:invalid)
    content = Map.get(body, "content", "")
    unless is_binary(content) and not String.contains?(content, <<0>>), do: throw(:invalid)

    with {:ok, text} <- Store.check_content(content, 0, files != [] or cards != []) do
      {:ok, %{text: text, cards: cards, files: files}, nil}
    end
  catch
    :invalid -> :invalid
  end

  defp list(m, key, max) do
    case Map.get(m, key, []) do
      v when is_list(v) and length(v) <= max -> v
      _ -> throw(:invalid)
    end
  end

  def file_metadata(meta, uploads) do
    {:ok, metadata!(meta, uploads)}
  catch
    :invalid -> :invalid
  end

  defp metadata!(meta, uploads) do
    names = Enum.map(uploads, fn {_, f} -> f.name end)
    if Enum.uniq(names) != names, do: throw(:invalid)

    by_id =
      Map.new(meta, fn item ->
        id = text_id(object(item)["id"])
        {id, item}
      end)

    if map_size(by_id) != length(meta), do: throw(:invalid)
    if Map.keys(by_id) -- Enum.map(uploads, &elem(&1, 0)) != [], do: throw(:invalid)

    Enum.map(uploads, fn {id, upload} ->
      item = by_id[id] || %{}
      if Map.get(item, "filename", upload.name) != upload.name, do: throw(:invalid)
      Map.put(upload, :description, text(item, "description", Files.max_description()))
    end)
  end

  defp text_id(n) when is_integer(n) and n in 0..9, do: n
  defp text_id(<<n>>) when n in ?0..?9, do: n - ?0
  defp text_id(_), do: throw(:invalid)
  defp object(v) when is_map(v), do: v
  defp object(_), do: throw(:invalid)

  defp text(map, key, max, required \\ false) do
    v = Map.get(map, key, "")

    unless is_binary(v) and not String.contains?(v, <<0>>) and String.length(v) <= max and
             (not required or String.trim(v) != ""),
           do: throw(:invalid)

    v
  end

  defp link(value, image \\ false)
  defp link(nil, _), do: nil
  defp link("attachment://" <> name = value, true) when name != "", do: value

  defp link(value, _) do
    case is_binary(value) && ShortLinks.check_target({:url, value}) do
      {:ok, true, url} -> url
      _ -> throw(:invalid)
    end
  end

  defp media(nil), do: nil
  defp media(%{"url" => url}) when is_binary(url), do: link(url, true)
  defp media(_), do: throw(:invalid)

  defp card(input) do
    e = object(input)
    author = object(Map.get(e, "author", %{}))
    footer = object(Map.get(e, "footer", %{}))
    if e["color"] != nil and e["color"] not in 0..0xFFFFFF, do: throw(:invalid)

    if e["timestamp"] != nil and
         not (is_binary(e["timestamp"]) and
                match?({:ok, _, _}, DateTime.from_iso8601(e["timestamp"]))),
       do: throw(:invalid)

    fields =
      for f <- list(e, "fields", 25) do
        inline = Map.get(object(f), "inline", false)
        unless is_boolean(inline), do: throw(:invalid)

        %{
          "name" => text(f, "name", 256, true),
          "value" => text(f, "value", 1024, true),
          "inline" => inline
        }
      end

    %{
      "kind" => "rich",
      "title" => text(e, "title", 256),
      "description" => text(e, "description", 4096),
      "url" => link(e["url"]) || "",
      "color" => e["color"],
      "timestamp" => e["timestamp"],
      "author_name" => text(author, "name", 256, author != %{}),
      "author_url" => link(author["url"]),
      "footer_text" => text(footer, "text", 2048, footer != %{}),
      "fields" => fields,
      "image" => media(e["image"]),
      "thumbnail" => media(e["thumbnail"]),
      "author_icon" => link(author["icon_url"], true),
      "footer_icon" => link(footer["icon_url"], true)
    }
  end

  defp length_of(e) do
    Enum.sum(for k <- ~w(title description author_name footer_text), do: String.length(e[k])) +
      Enum.sum(for f <- e["fields"], do: String.length(f["name"]) + String.length(f["value"]))
  end

  def prepare(guild, channel, %{files: uploads, cards: cards} = input, uploader \\ 0) do
    ns = Files.namespace(guild, channel)

    with {:ok, refs} <- upload(ns, uploads),
         {:ok, files} <- attach(guild, channel, ns, refs, uploader) do
      sources = for r <- refs, do: {r.name, r.description, r.blake3}
      embeds = resolve(cards, files, ns)

      if Enum.any?(
           embeds,
           &(String.trim(
               &1["title"] <> &1["description"] <> &1["author_name"] <> &1["footer_text"]
             ) == "" and &1["fields"] == [] and is_nil(&1["image"]) and is_nil(&1["thumbnail"]))
         ) do
        release(files ++ Embeds.files(embeds))
        :invalid
      else
        {:ok, %{input | files: files, cards: embeds} |> Map.put(:sources, {cards, sources})}
      end
    end
  end

  def release([]), do: :ok
  def release(files), do: Repo.transaction(fn -> Files.release!(files) end)

  defp upload_file(_ns, %{stored_hash: hash}), do: {:ok, hash}
  defp upload_file(ns, u), do: Files.put_webhook(ns, u.path, u.size)

  defp upload(ns, uploads) do
    Enum.reduce_while(uploads, {:ok, []}, fn u, {:ok, refs} ->
      case upload_file(ns, u) do
        {:ok, hash} ->
          ref = %{
            blake3: hash,
            name: u.name,
            description: u.description,
            spoiler: String.starts_with?(u.name, "SPOILER_")
          }

          {:cont, {:ok, refs ++ [ref]}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp attach(_, _, _, [], _), do: {:ok, []}

  defp attach(guild, channel, ns, refs, uploader) do
    limits = Instance.limits()

    hold = %{
      large: limits.large_attachment_bytes,
      decide: Files.Placement.webhook_decider(guild, channel)
    }

    with {:ok, files} <- Files.attach(ns, refs, limits.max_attachments_per_message, hold) do
      held =
        for %{"node_until" => until} = file <- files,
            is_integer(until),
            file["outside_quota"] != true,
            do: {ns, Base.decode16!(file["blake3"], case: :lower), file["size"]}

      case Files.Holds.check(%{id: uploader}, guild, held) do
        :ok ->
          {:ok, Enum.map(files, &Map.delete(&1, "torrent"))}

        error ->
          release(files)
          error
      end
    end
  end

  defp resolve([], _, _), do: []

  defp resolve(cards, files, ns) do
    enabled = Embeds.enabled?()

    requests =
      for {card, i} <- Enum.with_index(cards),
          k <- Embeds.image_keys(),
          url = card[k],
          do: {i, k, url}

    images =
      requests
      |> Task.async_stream(fn {i, k, url} -> {{i, k}, image(url, ns, files, enabled)} end,
        max_concurrency: 4,
        timeout: :infinity
      )
      |> Map.new(fn {:ok, pair} -> pair end)

    for {card, i} <- Enum.with_index(cards) do
      Enum.reduce(Embeds.image_keys(), card, fn k, c -> Map.put(c, k, images[{i, k}]) end)
    end
  end

  defp image("attachment://" <> name, ns, files, _) do
    with %{"mime" => "image/" <> _, "spoiler" => false} = file <-
           Enum.find(files, &(&1["name"] == name)),
         {:ok, copy} <- Files.copy_image(ns, file),
         do: copy,
         else: (_ -> nil)
  end

  defp image(url, ns, _, true) do
    case Embeds.preview_image(ns, url) do
      {:ok, %{"kind" => "image", "image" => image}} ->
        image

      {:ok, %{"image" => %{} = image}} ->
        release([image])
        nil

      _ ->
        nil
    end
  end

  defp image(_, _, _, _), do: nil
end
