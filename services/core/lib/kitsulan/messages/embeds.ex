defmodule Kitsulan.Messages.Embeds do
  @moduledoc """
  Превью ссылок (Ш6в, Р222–Р226). Ссылки из текста разворачивает узел Kitsunebi
  (`Kitsulan.Files.preview/2`); ядро кладёт карточки в сообщение обновлением — `pts` +1,
  `message_updated`, без отметки правки (Р224).

  - Когда: после отправки, правки и возврата превью (`schedule/2`) — фоном, отправка не ждёт
    чужого сайта. Готовые карточки применяет писатель канала (`apply_fresh/3`): сообщение с
    тех пор правили, превью убрали или удалили — карточки выбрасываются, ссылки на картинки
    снимаются.
  - Какие ссылки (`urls/1`): `http` и `https` из текста, не больше пяти, без повторов, в порядке
    текста. Не разворачиваются ссылки в коде, под спойлером `||…||` и в `<…>` — так автор сам
    просит ссылку без превью, как в Discord.
  - Правка оставляет превью ссылок, что остались в тексте (`kept/2`), и разворачивает только
    новые.
  - Убрать превью (Р226, `suppress/2`) — пусто и `embeds_suppressed`; правка их не вернёт.
  - Выключаются настройкой инстанса `link_previews` (Р299, панель или `kitsulan-admin settings`); без
    Kitsunebi превью нет.
  - Своя короткая ссылка (Р340, `Kitsulan.ShortLinks.unwrap/1`): на чужой сайт — карточка его цели
    под адресом короткой ссылки (клик ведёт через страницу-предупреждение, правка её узнаёт); на свой
    адрес и коды входа `/d/` — без карточки: клиент рисует цель сам.
  """

  alias Kitsulan.{Files, Messages, Repo}
  alias Kitsulan.Messages.{Message, Store}

  @max 5
  @max_url 2048
  @tasks __MODULE__.Tasks

  @doc "Включены ли превью: инстанс не выключил их, и у него есть Kitsunebi."
  @spec enabled?() :: boolean()
  def enabled?, do: Files.url() != nil and Kitsulan.Instance.settings().link_previews

  @doc "Ссылки текста для превью — в его порядке, без повторов, не больше #{@max}."
  @spec urls(String.t()) :: [String.t()]
  def urls(content) do
    content
    |> String.replace(~r/```.*?```/su, " ")
    |> String.replace(~r/`[^`]*`/u, " ")
    |> String.replace(~r/\|\|.*?\|\|/su, " ")
    |> then(&Regex.scan(~r{<https?://[^\s>]*>|https?://[^\s<>|`\[\]]+}iu, &1))
    |> Enum.flat_map(fn
      ["<" <> _] -> []
      [url] -> url |> trim() |> valid()
    end)
    |> Enum.uniq()
    |> Enum.take(@max)
  end

  # Знаки препинания после ссылки — не её часть; закрывающая скобка — её, если открыта в ней же
  # (`https://ru.wikipedia.org/wiki/Лиса_(значения)`).
  defp trim(url) do
    cond do
      String.ends_with?(url, ~w(. , : ; ! ? ' " * _ ~)) ->
        url |> String.slice(0..-2//1) |> trim()

      String.ends_with?(url, ")") and count(url, "(") < count(url, ")") ->
        url |> String.slice(0..-2//1) |> trim()

      true ->
        url
    end
  end

  defp count(text, char), do: length(String.split(text, char)) - 1

  # Ссылка в тексте может быть с кириллицей (IRI): её кодирует Kitsunebi, здесь только проверка.
  defp valid(url) do
    case URI.parse(url) do
      %URI{host: host, userinfo: nil}
      when is_binary(host) and host != "" and byte_size(url) <= @max_url ->
        # Р397. Карточка GIPHY остаётся ссылкой, без копирования в Kitsunebi.
        host = host |> String.downcase() |> String.trim_trailing(".")
        if host == "giphy.com" or String.ends_with?(host, ".giphy.com"), do: [], else: [url]

      _ ->
        []
    end
  end

  def preview_image(namespace, url) do
    if valid(url) == [url], do: Files.preview(namespace, url), else: :none
  end

  defp preview(namespace, url) do
    case Kitsulan.ShortLinks.unwrap(url) do
      :not_short ->
        Files.preview_gallery(namespace, url)

      {:url, target} ->
        with {:ok, cards} <- Files.preview_gallery(namespace, target),
             do: {:ok, Enum.map(cards, &Map.put(&1, "url", url))}

      _own_or_gone ->
        :none
    end
  end

  @doc "Превью, что остаются после правки текста: ссылок, которые в нём есть, — в его порядке."
  @spec kept([map()], String.t()) :: [map()]
  def kept([], _content), do: []

  def kept(embeds, content) do
    by_url = Enum.group_by(embeds, & &1["url"])
    Enum.flat_map(urls(content), &Map.get(by_url, &1, []))
  end

  @doc "Файлы превью — картинки: ссылки на них снимаются вместе с сообщением."
  @spec files([map()]) :: [map()]
  def files(embeds), do: for(e <- embeds, key <- image_keys(), is_map(e[key]), do: e[key])

  def image_keys, do: ~w(image thumbnail author_icon footer_icon)

  def copy_images(embeds, ns, current) do
    have = Enum.group_by(files(current), & &1["blake3"])

    {copies, {_, added}} =
      Enum.map_reduce(embeds, {have, []}, fn embed, acc ->
        Enum.reduce(image_keys(), {embed, acc}, fn key, {item, {existing, added}} = step ->
          case item[key] do
            %{"blake3" => hex} = image ->
              case existing[hex] do
                nil ->
                  case Files.copy_image(ns, image) do
                    {:ok, copy} -> {Map.put(item, key, copy), {existing, [copy | added]}}
                    {:error, error} -> throw({:copy_failed, error, added})
                  end

                [copy | rest] ->
                  remaining =
                    if rest == [],
                      do: Map.delete(existing, hex),
                      else: Map.put(existing, hex, rest)

                  {Map.put(item, key, copy), {remaining, added}}
              end

            _ ->
              step
          end
        end)
      end)

    {:ok, copies, added}
  catch
    {:copy_failed, error, added} ->
      if added != [], do: Repo.transaction(fn -> Files.release!(added) end)
      {:error, error}
  end

  @doc """
  Развернуть фоном ссылки сообщения, у которых ещё нет превью. Ничего нового, превью убраны
  или выключены — ничего не делает.
  """
  @spec schedule(non_neg_integer(), Message.t()) :: :ok
  def schedule(guild_id, %Message{} = message) do
    known = MapSet.new(message.embeds, & &1["url"])
    missing = message.content |> urls() |> Enum.reject(&MapSet.member?(known, &1))

    if missing != [] and not message.embeds_suppressed and enabled?() do
      %{channel_id: channel_id, id: id, content: content} = message

      # В кластере ядра (Р342) — на наименее загруженном узле; он не отвечает — здесь.
      args = [guild_id, channel_id, id, content, missing, message.author_id]

      try do
        {:ok, _} =
          Task.Supervisor.start_child(
            {@tasks, Kitsulan.Cluster.least_loaded()},
            __MODULE__,
            :unfurl,
            args
          )
      catch
        :exit, _ -> {:ok, _} = Task.Supervisor.start_child(@tasks, __MODULE__, :unfurl, args)
      end
    end

    :ok
  end

  @doc false
  # Карточки ссылок — параллельно; готовые отдаются писателю канала. Не принял — ссылки на
  # картинки снимаются.
  def unfurl(guild_id, channel_id, message_id, content, urls, actor \\ nil) do
    namespace = Files.namespace(guild_id, channel_id)

    fresh =
      urls
      |> Task.async_stream(&{&1, preview(namespace, &1)},
        max_concurrency: @max,
        # Тайм-ауты применяет Files. Не обрывать задачу с уже взятыми ссылками на файлы.
        timeout: :infinity
      )
      |> Enum.flat_map(fn
        {:ok, {url, {:ok, cards}}} -> Enum.map(cards, &{url, &1})
        _ -> []
      end)

    if fresh != [] do
      cards = Enum.map(fresh, &elem(&1, 1))

      checks =
        Kitsulan.Guilds.MediaFilter.prepare(guild_id, channel_id, actor, [], cards)

      case Messages.apply_embeds(guild_id, channel_id, message_id, content, fresh, checks) do
        {:ok, _} -> :ok
        {:error, _} -> release!(cards)
      end
    end

    :ok
  end

  @doc """
  Применить упорядоченные пары `{url, превью}` к сообщению — у писателя канала. Текст уже не тот или
  превью убраны — карточки выбрасываются. Превью ссылки, что уже есть, остаётся. `:unchanged` или
  `{:changed, сообщение, pts}`; лишние картинки снимаются той же транзакцией.
  """
  @spec apply_fresh(Message.t(), String.t(), Enumerable.t()) ::
          :unchanged | {:changed, Message.t(), pos_integer()}
  def apply_fresh(%Message{} = message, content, fresh) do
    fresh = Enum.group_by(fresh, &elem(&1, 0), &elem(&1, 1))

    if message.content != content or message.embeds_suppressed do
      release!(List.flatten(Map.values(fresh)))
      :unchanged
    else
      current = Enum.group_by(message.embeds, & &1["url"])
      urls = urls(content)
      embeds = Enum.flat_map(urls, fn url -> current[url] || fresh[url] || [] end)

      # Свежая карточка нужна, только если превью этой ссылки ещё нет.
      used = for url <- urls, current[url] == nil, do: url
      unused = fresh |> Map.drop(used) |> Map.values() |> List.flatten()

      if embeds == message.embeds do
        release!(unused)
        :unchanged
      else
        {:ok, {updated, pts}} =
          Repo.transaction(fn ->
            Files.release!(files(unused))
            Store.set_embeds!(message, embeds, false)
          end)

        {:changed, updated, pts}
      end
    end
  end

  @doc """
  Убрать превью (`true`) или вернуть (`false`) — у писателя канала, права он проверил. Уже так —
  `:unchanged`. Убранные картинки снимаются; вернуть — ссылки развернёт `schedule/2`.
  """
  @spec suppress(Message.t(), boolean()) :: :unchanged | {:changed, Message.t(), pos_integer()}
  def suppress(%Message{embeds_suppressed: same}, same), do: :unchanged

  def suppress(%Message{} = message, suppressed) do
    {:ok, {updated, pts}} =
      Repo.transaction(fn ->
        Files.release!(files(message.embeds))
        Store.set_embeds!(message, [], suppressed)
      end)

    {:changed, updated, pts}
  end

  defp release!([]), do: :ok

  defp release!(embeds) do
    {:ok, :ok} = Repo.transaction(fn -> Files.release!(files(embeds)) end)
    :ok
  end
end
