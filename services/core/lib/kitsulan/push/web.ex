defmodule Kitsulan.Push.Web do
  @moduledoc "Р404. Web Push (RFC 8291) и подпись VAPID (RFC 8292)."
  @hosts ~w(fcm.googleapis.com updates.push.services.mozilla.com web.push.apple.com)

  def load! do
    case System.get_env("KITSULAN_WEB_PUSH_FILE", "") do
      "" -> :ok
      path -> :persistent_term.put(__MODULE__, parse!(File.read!(path)))
    end
  end

  def config, do: :persistent_term.get(__MODULE__, nil)

  def parse!(json) do
    %{"key" => key, "subject" => subject} = settings = Jason.decode!(json)
    prefixes = Map.get(settings, "unified_push_prefixes", [])
    true = is_list(prefixes) and length(prefixes) <= 64
    <<seed::binary-size(32)>> = Base.decode64!(key)
    true = Regex.match?(~r/\A(?:mailto:[^\s@]+@[^\s@]+|https:\/\/[^\s]+)\z/, subject)
    private = mac(seed, "kitsulan.webpush.vapid.v1")

    {<<4, x::binary-size(32), y::binary-size(32)>> = public, _} =
      :crypto.generate_key(:ecdh, :secp256r1, private)

    signer =
      JOSE.JWK.from_map(%{
        "kty" => "EC",
        "crv" => "P-256",
        "x" => encode(x),
        "y" => encode(y),
        "d" => encode(private)
      })

    %{
      unified: Enum.map(prefixes, &prefix!/1),
      public: public,
      signer: signer,
      subject: subject,
      seal: mac(seed, "kitsulan.webpush.seal.v1"),
      index: mac(seed, "kitsulan.webpush.index.v1")
    }
  rescue
    _ -> raise ArgumentError, "Проверьте секрет KITSULAN_WEB_PUSH_FILE"
  end

  # Только известные HTTPS-службы. Клиент не может выбрать хост, порт или схему.
  def origin(endpoint) when byte_size(endpoint) in 30..2048 do
    with {:ok, %URI{scheme: "https", host: host, port: 443, path: path}} when host in @hosts <-
           URI.new(endpoint),
         true <- is_binary(path) and Regex.match?(~r/\A\/[A-Za-z0-9._~:\/=-]+\z/, path),
         true <- endpoint == "https://" <> host <> path do
      "https://" <> host
    else
      _ -> nil
    end
  end

  def origin(_), do: nil

  # Префикс выбирает администратор. Клиент может дописать только непрозрачный
  # идентификатор, без смены узла и переходов по каталогам. У ntfy бывает фиксированный ?up=1.
  defp prefix!(prefix) do
    {:ok, %URI{scheme: "https", host: host, port: port, path: path}} = URI.new(prefix)
    true = port in 1..65535 and host not in @hosts
    true = Regex.match?(~r/\A[a-z0-9][a-z0-9.-]*\z/, host)
    true = Regex.match?(~r/\A\/[a-zA-Z0-9_~-][a-zA-Z0-9_~\/-]*\z/, path)
    origin = "https://" <> host <> if(port == 443, do: "", else: ":#{port}")
    true = prefix == origin <> path
    {prefix, origin}
  end

  def unified_origin(cfg, endpoint) when byte_size(endpoint) <= 2048 do
    Enum.find_value(cfg.unified, fn {prefix, origin} ->
      with true <- String.starts_with?(endpoint, prefix),
           token =
             endpoint |> String.replace_prefix(prefix, "") |> String.replace_suffix("?up=1", ""),
           true <- Regex.match?(~r/\A[A-Za-z0-9_~:-][A-Za-z0-9._~:=-]*\z/, token) do
        origin
      else
        _ -> nil
      end
    end)
  end

  def unified_origin(_, _), do: nil

  def delivery_origin(cfg, endpoint), do: origin(endpoint) || unified_origin(cfg, endpoint)

  def post(cfg, origin, endpoint, client, auth, payload) do
    body = encrypt(client, auth, payload)

    headers = [
      {"authorization", authorization(cfg, origin)},
      {"ttl", "60"},
      {"content-encoding", "aes128gcm"},
      {"content-type", "application/octet-stream"}
    ]

    # ntfy обрабатывает двоичный payload без пересылки через Firebase.
    headers =
      if unified_origin(cfg, endpoint), do: [{"x-unifiedpush", "1"} | headers], else: headers

    options = [
      url: endpoint,
      method: :post,
      headers: headers,
      body: body,
      redirect: false,
      retry: false,
      receive_timeout: 5000,
      connect_options: [timeout: 3000],
      decode_body: false
    ]

    case Req.request(
           Keyword.merge(options, Application.get_env(:kitsulan, :web_push_http_options, []))
         ) do
      {:ok, %{status: status}} when status in [404, 410] -> :gone
      {:ok, %{status: status}} when status in [408, 429] or status >= 500 -> :retry
      {:ok, %{status: status}} when status in 200..299 -> :done
      {:ok, _} -> :rejected
      _ -> :retry
    end
  rescue
    # Не записывать исключение HTTP с адресом подписки.
    _ -> :retry
  end

  def valid_key?(<<4, _::binary-size(64)>> = client) do
    {_, private} = :crypto.generate_key(:ecdh, :secp256r1)
    byte_size(:crypto.compute_key(:ecdh, client, private, :secp256r1)) == 32
  rescue
    _ -> false
  end

  def valid_key?(_), do: false

  defp mac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
  defp encode(data), do: Base.url_encode64(data, padding: false)
  def fingerprint(config, endpoint), do: mac(config.index, endpoint)

  def seal(config, did, data) do
    iv = :crypto.strong_rand_bytes(12)

    {cipher, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, config.seal, iv, data, <<did::64>>, true)

    iv <> tag <> cipher
  end

  def open(config, did, <<iv::binary-size(12), tag::binary-size(16), cipher::binary>>) do
    :crypto.crypto_one_time_aead(:aes_256_gcm, config.seal, iv, cipher, <<did::64>>, tag, false)
  end

  def open(_, _, _), do: :error

  def authorization(cfg, origin) do
    claims = %{"aud" => origin, "exp" => System.system_time(:second) + 3600, "sub" => cfg.subject}

    {_, jwt} =
      JOSE.JWT.sign(cfg.signer, %{"alg" => "ES256", "typ" => "JWT"}, claims) |> JOSE.JWS.compact()

    "vapid t=" <> jwt <> ", k=" <> encode(cfg.public)
  end

  def encrypt(client, auth, payload) do
    {public, private} = :crypto.generate_key(:ecdh, :secp256r1)
    secret = :crypto.compute_key(:ecdh, client, private, :secp256r1)
    salt = :crypto.strong_rand_bytes(16)
    ikm = mac(mac(auth, secret), "WebPush: info" <> <<0>> <> client <> public <> <<1>>)
    prk = mac(salt, ikm)
    key = binary_part(mac(prk, "Content-Encoding: aes128gcm" <> <<0, 1>>), 0, 16)
    nonce = binary_part(mac(prk, "Content-Encoding: nonce" <> <<0, 1>>), 0, 12)

    {cipher, tag} =
      :crypto.crypto_one_time_aead(
        :aes_128_gcm,
        key,
        nonce,
        payload <> <<2>> <> :binary.copy(<<0>>, 1023 - byte_size(payload)),
        "",
        true
      )

    salt <> <<4096::32, 65>> <> public <> cipher <> tag
  end
end
