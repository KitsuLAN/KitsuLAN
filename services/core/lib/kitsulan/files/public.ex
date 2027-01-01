defmodule Kitsulan.Files.Public do
  @moduledoc """
  Публичный неймспейс сообщества на узле Kitsunebi (Р307, разбор «В»): его файлы узел отдаёт без
  паспорта по адресу (`{files_url}/v1/public/{blake3}`), а последнюю версию релиза называет указатель,
  подписанный ключом инстанса (`docs/contracts/kitsunebi_release.md`). Здесь — запросы ядра к узлу:
  открыть неймспейс, положить манифест, отправить указатель. Что публиковать и кому — решает
  `Kitsulan.Releases`.
  """

  alias Kitsulan.{Error, Files}

  require Logger

  @ttl 60

  @doc "Публичный неймспейс сообщества."
  @spec namespace(non_neg_integer()) :: String.t()
  def namespace(guild_id), do: "kitsulan:public:#{guild_id}"

  # Паспорт на чтение всего пространства остаётся в ядре. Клиент сверяет
  # BLAKE3 ответа KNH1 с собственным списком перед пропуском загрузки.
  def presence(_ns, "", _upload), do: {:ok, ""}

  def presence(ns, hashes, upload) do
    count = div(byte_size(hashes), 32)
    read = passport(ns, %{"action" => "cas:download", "resource" => "*"})

    with {:ok, base} <- Files.internal_base() do
      case Req.post(base <> "/v1/ns/#{ns}/batch/present",
             headers: [
               {"authorization", "Bearer " <> read},
               {"kitsunebi-passport", upload},
               {"content-type", "application/octet-stream"}
             ],
             body: <<"KNH1", count::16, hashes::binary>>,
             decode_body: false,
             redirect: false,
             retry: false,
             receive_timeout: 10_000
           ) do
        {:ok, %{status: 200, body: <<"KNH1", ^count::16, _::binary>> = reply}}
        when byte_size(reply) == 38 + div(count + 7, 8) ->
          {:ok, reply}

        {:ok, %{status: status}} when status in [404, 405, 501] ->
          {:ok, ""}

        {:ok, %{status: status}} when status in [401, 403] ->
          {:error, Error.new(:permission_denied, "хранилище отказало в проверке файлов")}

        _ ->
          {:error,
           Error.new(:unavailable, "не удалось проверить файлы релиза",
             reason: :storage_unavailable
           )}
      end
    end
  end

  @doc "Размер объекта до установки публичной ссылки. Паспорт действует только для этого хеша."
  @spec object_size(String.t(), binary()) :: {:ok, pos_integer()} | {:error, Error.t()}
  def object_size(ns, hash) do
    hex = Base.encode16(hash, case: :lower)
    read = passport(ns, %{"action" => "cas:download", "resource" => "blake3:" <> hex})

    with {:ok, base} <- Files.internal_base() do
      case request(read, base, :head, "/v1/ns/#{ns}/blob/#{hex}",
             redirect: false,
             compressed: false
           ) do
        {:ok, %Req.Response{status: 200} = response} ->
          with [length] <- Req.Response.get_header(response, "content-length"),
               {size, ""} when size > 0 <- Integer.parse(length) do
            {:ok, size}
          else
            _ -> size_error()
          end

        {:ok, %{status: 404}} ->
          {:error,
           Error.invalid("attachments.blake3", "файла нет: загрузите его заново",
             reason: :not_found
           )}

        _ ->
          size_error()
      end
    end
  end

  defp size_error do
    {:error,
     Error.new(:unavailable, "хранилище не назвало размер файла", reason: :storage_unavailable)}
  end

  @doc "Сделать неймспейс публичным на узле; повтор — не ошибка."
  @spec open(String.t()) :: :ok | {:error, Error.t()}
  def open(namespace) do
    with {:ok, base} <- Files.internal_base() do
      passport(namespace, %{"action" => "ns:public"})
      |> request(base, :put, "/v1/ns/#{namespace}/public", json: %{public: true})
      |> reply("открыть публичный неймспейс")
      |> case do
        {:ok, _body} -> :ok
        error -> error
      end
    end
  end

  @doc "Положить файл — манифест релиза — в неймспейс: адрес BLAKE3 (hex)."
  @spec put(String.t(), binary()) :: {:ok, String.t()} | {:error, Error.t()}
  def put(namespace, bytes) do
    with {:ok, base} <- Files.internal_base(),
         {:ok, %{"blake3" => hex}} <-
           passport(namespace, %{"action" => "cas:upload", "max_bytes" => byte_size(bytes)})
           |> request(base, :put, "/v1/ns/#{namespace}/blob", body: bytes, auth: :bearer)
           |> reply("положить манифест") do
      {:ok, hex}
    end
  end

  @doc "Подписать указатель релиза ключом инстанса."
  @spec sign_pointer(map()) :: String.t()
  def sign_pointer(claims), do: Files.sign(claims, "kitsunebi-release")

  @doc "Подписать список источников неймспейса (В3) ключом инстанса."
  @spec sign_sources(map()) :: String.t()
  def sign_sources(claims), do: Files.sign(claims, "kitsunebi-sources")

  @doc "Отдать список источников узлу: он проверит подпись и номер; зеркала возьмут его оттуда."
  @spec put_sources(String.t()) :: :ok | {:error, Error.t()}
  def put_sources(token) do
    with {:ok, base} <- Files.internal_base(),
         {:ok, _} <-
           request(nil, base, :put, "/v1/public/sources", body: token)
           |> reply("отдать список источников") do
      :ok
    end
  end

  @doc "Отдать указатель узлу: он проверит подпись, номер и манифест."
  @spec put_pointer(String.t()) :: :ok | {:error, Error.t()}
  def put_pointer(token) do
    with {:ok, base} <- Files.internal_base(),
         {:ok, _} <-
           request(nil, base, :put, "/v1/public/releases", body: token)
           |> reply("отдать указатель") do
      :ok
    end
  end

  defp passport(namespace, claims) do
    now = System.system_time(:second)

    Map.merge(
      %{"sub" => "core", "namespace" => namespace, "iat" => now, "exp" => now + @ttl},
      claims
    )
    |> Files.sign()
  end

  defp request(passport, base, method, path, options) do
    {auth, options} = Keyword.pop(options, :auth, :header)

    headers =
      case {passport, auth} do
        {nil, _} -> []
        {passport, :bearer} -> [{"authorization", "Bearer " <> passport}]
        {passport, :header} -> [{"kitsunebi-passport", passport}]
      end

    Req.request(
      [
        method: method,
        url: base <> path,
        headers: headers,
        receive_timeout: 10_000,
        retry: :transient,
        max_retries: 2
      ] ++ options
    )
  end

  defp reply({:ok, %{status: status, body: body}}, _what) when status in [200, 201],
    do: {:ok, body}

  defp reply({:ok, %{status: status, body: body}}, what) do
    Logger.warning("kitsunebi: #{what} → #{status}: #{inspect(body)}")

    {:error,
     Error.new(:unavailable, "хранилище файлов отказало: #{what}", reason: :storage_unavailable)}
  end

  defp reply({:error, reason}, what) do
    Logger.warning("kitsunebi: #{what}: #{inspect(reason)}")
    {:error, Error.new(:unavailable, "хранилище файлов недоступно", reason: :storage_unavailable)}
  end
end
