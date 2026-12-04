defmodule Kitsulan.Messages.Torrents do
  @moduledoc """
  Чужие торренты сообщения (Р357): `.torrent`-вложения и magnet-ссылки текста, которые сводит трекер
  сообщества — узел Kitsunebi только знакомит людей в рое, байтов раздачи не хранит и не раздаёт.

  Берутся, только когда администратор включил трекер (`Kitsulan.Instance.torrent_tracker?/0`) и у автора
  есть право `share_torrents` в канале; приватные торренты (BEP 27) — никогда. Сведения `.torrent`
  разбирает Kitsunebi при загрузке (`meta.torrent`, приходит со ссылкой на файл,
  `Kitsulan.Files.attach/4`); у magnet-ссылки — только хеши и имя `dn`. Строки `message_torrents` пишет
  `Kitsulan.Messages.Store`, ссылки ядра на рой — очередь `tracker_ops` (`Kitsulan.Files.Releaser`).

  Торрент — строковые ключи, как в `Message.torrents`: "v1" (SHA-1, hex), "v2" (SHA-256, hex), "name",
  "size", "files", "attachment" (BLAKE3 `.torrent`-вложения, hex; у magnet-ссылки — нет).
  """

  @max 10
  @name_limit 255

  @type t :: %{optional(String.t()) => term()}

  @doc "Сколько торрентов у сообщения самое большее."
  def max, do: @max

  @doc """
  Торренты нового сообщения: сначала `.torrent`-вложения, затем magnet-ссылки текста; один торрент —
  один раз (по любому общему хешу), не больше #{@max}.
  """
  @spec collect([map()], String.t()) :: [t()]
  def collect(attachments, content), do: unique(from_attachments(attachments) ++ magnets(content))

  @doc """
  Торренты после правки текста: `.torrent`-вложения остаются, magnet-ссылки — по новому тексту. Без
  права (`allowed?` ложно) новые ссылки не берутся, а уже сведённые остаются, пока они в тексте.
  """
  @spec edited([t()], String.t(), boolean()) :: [t()]
  def edited(current, content, allowed?) do
    {files, links} = Enum.split_with(current, &Map.has_key?(&1, "attachment"))
    kept = MapSet.new(links, &swarm/1)
    fresh = for link <- magnets(content), allowed? or swarm(link) in kept, do: link
    unique(files ++ fresh)
  end

  @doc "Торренты после удаления вложения: без того, что пришёл с этим файлом, если такого файла больше нет."
  @spec without_attachment([t()], [map()]) :: [t()]
  def without_attachment(current, attachments) do
    left = MapSet.new(attachments, & &1["blake3"])
    Enum.filter(current, &(not Map.has_key?(&1, "attachment") or &1["attachment"] in left))
  end

  @doc "Рой торрента: хеш v1, у торрента только v2 — начало его хеша (20 байтов), как в анонсе."
  @spec swarm(t()) :: binary()
  def swarm(%{"v1" => v1}) when is_binary(v1), do: Base.decode16!(v1, case: :lower)
  def swarm(%{"v2" => v2}), do: v2 |> Base.decode16!(case: :lower) |> binary_part(0, 20)

  @doc "Хеши, которыми торрент анонсируют (20 байтов): v1 и начало v2."
  @spec announced(t()) :: [binary()]
  def announced(torrent) do
    v1 = torrent["v1"] && Base.decode16!(torrent["v1"], case: :lower)
    v2 = torrent["v2"] && torrent["v2"] |> Base.decode16!(case: :lower) |> binary_part(0, 20)
    Enum.reject([v1, v2], &is_nil/1)
  end

  @doc "`.torrent`-вложения, которые разобрал Kitsunebi (`\"torrent\"` в сведениях файла), кроме приватных."
  @spec from_attachments([map()]) :: [t()]
  def from_attachments(attachments) do
    # Хеши — парой: присваивание в `for` — ещё и фильтр, `nil` одного хеша отбросил бы торрент.
    for %{"torrent" => %{} = t, "blake3" => blake3} <- attachments,
        t["private"] != true,
        {v1, v2} = {hex(t["v1"], 40), hex(t["v2"], 64)},
        v1 != nil or v2 != nil do
      compact(%{
        "v1" => v1,
        "v2" => v2,
        "name" => name(t["name"]),
        "size" => non_negative(t["size"]),
        "files" => non_negative(t["files"]),
        "attachment" => blake3
      })
    end
  end

  @doc """
  magnet-ссылки текста (BEP 9): `xt=urn:btih:` — v1, 40 знаков hex или 32 base32; `xt=urn:btmh:1220…` —
  v2 (multihash SHA-256, BEP 52); имя — `dn`. Ссылки в коде не берутся: там они — пример, а не раздача.
  """
  @spec magnets(String.t()) :: [t()]
  def magnets(content) do
    content
    |> String.replace(~r/```.*?```/su, " ")
    |> String.replace(~r/`[^`]*`/u, " ")
    |> then(&Regex.scan(~r/magnet:\?[^\s<>"'`|\[\]]+/iu, &1))
    |> Enum.flat_map(fn [uri] -> List.wrap(magnet(uri)) end)
  end

  defp magnet(uri) do
    params =
      uri
      |> trim_paren()
      |> String.slice(8..-1//1)
      |> String.split("&", trim: true)
      |> Enum.map(fn pair ->
        case String.split(pair, "=", parts: 2) do
          [key, value] -> {key, decode(value)}
          [key] -> {key, ""}
        end
      end)

    topics = for {key, value} <- params, key == "xt" or String.starts_with?(key, "xt."), do: value
    v1 = Enum.find_value(topics, &btih/1)
    v2 = Enum.find_value(topics, &btmh/1)
    dn = Enum.find_value(params, fn {key, value} -> key == "dn" && value end)

    if v1 || v2,
      do: compact(%{"v1" => v1, "v2" => v2, "name" => name(dn), "size" => 0, "files" => 0})
  end

  # Закрывающая скобка Markdown-ссылки `[…](magnet:…)` — не часть адреса.
  defp trim_paren(uri) do
    if String.ends_with?(uri, ")") and count(uri, "(") < count(uri, ")"),
      do: String.slice(uri, 0..-2//1),
      else: uri
  end

  defp count(text, char), do: length(String.split(text, char)) - 1

  defp decode(value) do
    URI.decode_www_form(value)
  rescue
    ArgumentError -> value
  end

  defp btih("urn:btih:" <> hash) do
    case byte_size(hash) do
      40 ->
        hex(String.downcase(hash), 40)

      32 ->
        with {:ok, bytes} <- Base.decode32(String.upcase(hash)),
             do: Base.encode16(bytes, case: :lower),
             else: (_ -> nil)

      _ ->
        nil
    end
  end

  defp btih(_), do: nil

  defp btmh("urn:btmh:1220" <> hash), do: hex(String.downcase(hash), 64)
  defp btmh(_), do: nil

  defp hex(value, length) when is_binary(value) and byte_size(value) == length do
    if value =~ ~r/\A[0-9a-f]+\z/, do: value
  end

  defp hex(_value, _length), do: nil

  defp name(name) when is_binary(name) do
    clean =
      name
      |> String.replace(~r/[\x00-\x1f\x7f]/u, " ")
      |> String.trim()

    if String.valid?(clean), do: String.slice(clean, 0, @name_limit), else: ""
  end

  defp name(_), do: ""

  defp non_negative(n) when is_integer(n) and n >= 0, do: n
  defp non_negative(_), do: 0

  defp compact(torrent), do: Map.reject(torrent, fn {_key, value} -> is_nil(value) end)

  # Один торрент — один раз: у гибрида и его magnet-ссылки v1 может не быть у одного из них.
  defp unique(torrents) do
    torrents
    |> Enum.reduce({[], MapSet.new()}, fn torrent, {kept, seen} ->
      hashes = Enum.reject([torrent["v1"], torrent["v2"]], &is_nil/1)

      if Enum.any?(hashes, &MapSet.member?(seen, &1)),
        do: {kept, seen},
        else: {[torrent | kept], Enum.into(hashes, seen)}
    end)
    |> elem(0)
    |> Enum.reverse()
    |> Enum.take(@max)
  end
end
