defmodule KitsulanWeb.ExpressionImage do
  @moduledoc """
  `GET /emojis/{id}.{расширение}` и `GET /stickers/{id}.{расширение}` — картинка своего эмодзи или
  стикера по id (Р292). Клиент Fluxer строит их адрес только из id — так он показывает и эмодзи
  сообществ, где человека нет. Ядро отвечает
  переадресацией на файл в Kitsunebi с ключом узла гостя (Р366; без него — с паспортом на чтение
  ровно этого файла, `Kitsulan.Files.public_image/1`); подсказка `size` клиента — рамка для уменьшенной копии (Р210).
  Без `animated=true` клиент не хочет движения (окно не в фокусе, анимация выключена) — Kitsunebi
  отдаёт неподвижный первый кадр анимации (`still=1`); у неподвижной картинки его нет, и параметр
  ничего не меняет.
  Нет такого или сообщество удалено — 404: эмодзи клиент покажет `:name:`.

  Переадресацию браузер помнит 10 минут — ключу гостя остаётся не меньше 20 минут, паспорт живёт час.
  """

  import Plug.Conn

  alias Kitsulan.Files
  alias Kitsulan.Guilds.{Emojis, Stickers}

  @cache "public, max-age=600"

  @doc "`kind: :emoji | :sticker`."
  def init(opts), do: Keyword.fetch!(opts, :kind)

  def call(%Plug.Conn{path_params: %{"file" => file}} = conn, kind) do
    conn = fetch_query_params(conn)

    with {:ok, id} <- id_of(file),
         hash when is_binary(hash) <- image(kind, id),
         {:ok, image} <- Files.public_image(hash) do
      conn
      |> put_resp_header(
        "location",
        image.url <> size_hint(conn.query_params["size"]) <> still(conn.query_params["animated"])
      )
      |> put_resp_header("cache-control", @cache)
      |> send_resp(302, "")
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  defp image(:emoji, id), do: Emojis.image(id)
  defp image(:sticker, id), do: Stickers.image(id)

  # «123.webp» → 123; id — до 19 цифр, чтобы влезть в bigint.
  defp id_of(file) do
    case Regex.run(~r/^(\d{1,19})(?:\.\w+)?$/, file) do
      [_, id] -> {:ok, String.to_integer(id)}
      nil -> :error
    end
  end

  defp still("true"), do: ""
  defp still(_animated), do: "&still=1"

  defp size_hint(size) do
    case Integer.parse(size || "") do
      {px, ""} when px in 16..1024 -> "&width=#{px}&height=#{px}"
      _ -> ""
    end
  end
end
