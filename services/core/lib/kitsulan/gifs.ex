defmodule Kitsulan.Gifs do
  @moduledoc "Отдельные источники GIF инстанса. Клиент выбирает только известный идентификатор."
  alias Kitsulan.Error
  @limit 24

  defp sources do
    opts = Application.get_env(:kitsulan, :gif_sources, [])

    builtins =
      [
        %{
          "id" => "klipy",
          "name" => "KLIPY",
          "url" => "https://api.klipy.com/v2",
          "format" => "tenor",
          "key" => opts[:klipy]
        },
        %{"id" => "giphy", "name" => "GIPHY", "key" => opts[:giphy]}
      ]
      |> Enum.reject(&(&1["key"] in [nil, ""]))

    extra =
      case Jason.decode(opts[:extra] || "") do
        {:ok, list} when is_list(list) -> Enum.filter(list, &valid?/1)
        _ -> []
      end

    Enum.uniq_by(builtins ++ extra, & &1["id"])
  end

  defp valid?(%{"id" => id, "name" => name} = s) when is_binary(id) and is_binary(name) do
    id not in ["local", "giphy", "klipy"] and Regex.match?(~r/^[a-z0-9_-]{1,48}$/, id) and
      name != "" and (is_nil(s["key"]) or is_binary(s["key"])) and
      case s["format"] || "custom" do
        "catalog" -> is_list(s["items"])
        f when f in ["custom", "tenor"] -> url?(s["url"])
        _ -> false
      end
  end

  defp valid?(_), do: false

  def providers do
    for s <- sources(),
        do: %{
          id: s["id"],
          name: s["name"],
          client_key: if(s["id"] == "giphy", do: s["key"], else: "")
        }
  end

  def search(id, q, locale) do
    q = String.trim(q)

    locale =
      if Regex.match?(~r/^[a-zA-Z]{2,3}([-_][a-zA-Z]{2,4})?$/, locale),
        do: String.replace(locale, "-", "_"),
        else: "en_US"

    cond do
      String.length(q) > 128 -> {:error, Error.invalid("query", "до 128 символов")}
      s = Enum.find(sources(), &(&1["id"] == id and id != "giphy")) -> results(s, q, locale)
      true -> {:error, Error.invalid("provider", "неизвестный источник")}
    end
  end

  defp results(%{"format" => "catalog", "items" => items}, q, _) do
    terms = String.split(String.downcase(q))

    items
    |> Stream.filter(fn
      %{"title" => title} = item when is_binary(title) ->
        text =
          [title | List.wrap(item["tags"])]
          |> Enum.filter(&is_binary/1)
          |> Enum.join(" ")
          |> String.downcase()

        Enum.all?(terms, &String.contains?(text, &1))

      _ ->
        false
    end)
    |> normalize()
  end

  defp results(s, q, locale) do
    params = [q: q, locale: locale, limit: @limit]

    {path, params, headers} =
      if s["format"] == "tenor" do
        path = if q == "", do: "/featured", else: "/search"

        {path,
         params ++ [key: s["key"] || "", media_filter: "gif,tinygif", contentfilter: "high"], []}
      else
        {"/search", params,
         if(s["key"], do: [{"authorization", "Bearer " <> s["key"]}], else: [])}
      end

    case Req.get(String.trim_trailing(s["url"], "/") <> path,
           params: params,
           headers: headers,
           redirect: false,
           retry: false,
           receive_timeout: 4500
         ) do
      {:ok, %{status: 200, body: body}} ->
        case body do
          %{"results" => rows} when is_list(rows) -> rows |> Stream.map(&tenor/1) |> normalize()
          %{"gifs" => rows} when is_list(rows) -> normalize(rows)
          rows when is_list(rows) -> normalize(rows)
          _ -> unavailable()
        end

      _ ->
        unavailable()
    end
  rescue
    _ -> unavailable()
  end

  defp unavailable, do: {:error, Error.new(:unavailable, "источник GIF недоступен")}

  defp tenor(%{"media_formats" => %{"gif" => %{"url" => url, "dims" => [w, h]}} = formats} = row) do
    preview =
      case formats["tinygif"] do
        %{"url" => u} -> u
        _ -> url
      end

    %{
      "url" => url,
      "preview" => preview,
      "width" => w,
      "height" => h,
      "id" => row["id"],
      "title" => row["content_description"] || row["title"]
    }
  end

  defp tenor(_), do: nil

  defp url?(url) when is_binary(url) and byte_size(url) <= 2048 do
    not Regex.match?(~r/[\s\\\x00-\x1f]/u, url) and
      match?(
        %URI{scheme: scheme, host: h, userinfo: nil}
        when scheme in ["http", "https"] and h not in [nil, ""],
        URI.parse(url)
      )
  end

  defp url?(_), do: false
  defp dim(v) when is_integer(v) and v in 1..65535, do: v
  defp dim(_), do: 0

  defp normalize(rows) do
    gifs =
      rows
      |> Stream.flat_map(fn
        %{"url" => url} = r ->
          preview = r["preview"] || url

          if url?(url) and url?(preview) do
            [
              %{
                id: if(is_binary(r["id"]), do: r["id"], else: url),
                url: url,
                preview: preview,
                title: if(is_binary(r["title"]), do: String.slice(r["title"], 0, 256), else: ""),
                width: dim(r["width"]),
                height: dim(r["height"])
              }
            ]
          else
            []
          end

        _ ->
          []
      end)
      |> Enum.take(@limit)

    {:ok, gifs}
  end
end
