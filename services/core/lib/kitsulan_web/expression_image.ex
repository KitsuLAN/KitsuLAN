defmodule KitsulanWeb.ExpressionImage do
  @moduledoc """
  `GET /emojis/{id}.{расширение}` — картинка своего эмодзи по id (Р292). Клиент Fluxer строит адрес
  эмодзи только из id — так он показывает и эмодзи сообществ, где человека нет. Ядро отвечает
  переадресацией на файл в Kitsunebi с паспортом на чтение ровно этого файла
  (`Kitsulan.Files.public_image/1`); подсказка `size` клиента — рамка для уменьшенной копии (Р210).
  Эмодзи нет или его сообщество удалено — 404: клиент покажет `:name:`.

  Переадресацию браузер помнит 10 минут — паспорт живёт час.
  """

  import Plug.Conn

  alias Kitsulan.Files
  alias Kitsulan.Guilds.Emojis

  @cache "public, max-age=600"

  def init(opts), do: opts

  def call(%Plug.Conn{path_params: %{"file" => file}} = conn, _opts) do
    conn = fetch_query_params(conn)

    with {:ok, id} <- id_of(file),
         hash when is_binary(hash) <- Emojis.image(id),
         {:ok, image} <- Files.public_image(hash) do
      conn
      |> put_resp_header("location", image.url <> size_hint(conn.query_params["size"]))
      |> put_resp_header("cache-control", @cache)
      |> send_resp(302, "")
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  # «123.webp» → 123; id — до 19 цифр, чтобы влезть в bigint.
  defp id_of(file) do
    case Regex.run(~r/^(\d{1,19})(?:\.\w+)?$/, file) do
      [_, id] -> {:ok, String.to_integer(id)}
      nil -> :error
    end
  end

  defp size_hint(size) do
    case Integer.parse(size || "") do
      {px, ""} when px in 16..1024 -> "&width=#{px}&height=#{px}"
      _ -> ""
    end
  end
end
