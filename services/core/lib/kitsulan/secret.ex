defmodule Kitsulan.Secret do
  @moduledoc """
  Случайные секреты ядра и их хеши.

  * Токен сессии — `kls_` + 256 случайных бит в base64url. Приставка
    позволяет сканерам секретов узнавать токены KitsuLAN.
  * Код — коды восстановления, приглашения на инстанс, код настройки:
    50 случайных бит, 10 символов Crockford base32 в виде `XXXXX-XXXXX`.
    Набирается руками, поэтому без похожих символов, без учёта регистра и
    дефиса.

  Секреты высокой энтропии хранятся как SHA-256: медленный хеш (Argon2)
  нужен только паролям, которые выбирает человек.
  """

  import Bitwise

  @alphabet ~c"0123456789ABCDEFGHJKMNPQRSTVWXYZ"
  @code_symbols 10

  @spec token() :: String.t()
  def token, do: "kls_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  @spec code() :: String.t()
  def code do
    <<value::50, _::6>> = :crypto.strong_rand_bytes(7)

    symbols =
      for i <- (@code_symbols - 1)..0//-1, into: "" do
        <<Enum.at(@alphabet, value >>> (i * 5) &&& 31)>>
      end

    String.slice(symbols, 0, 5) <> "-" <> String.slice(symbols, 5, 5)
  end

  @doc """
  Приводит набранный код к каноническому виду: верхний регистр, без
  пробелов и дефисов, `I`/`L` → `1`, `O` → `0` (правила Crockford).
  """
  @spec normalize_code(String.t()) :: String.t()
  def normalize_code(input) do
    input
    |> String.upcase()
    |> String.replace(~r/[\s-]/u, "")
    |> String.replace(["I", "L"], "1")
    |> String.replace("O", "0")
  end

  @doc "Код в том виде, в каком он хранится открыто: `XXXXX-XXXXX`."
  @spec canonical_code(String.t()) :: String.t()
  def canonical_code(input) do
    case normalize_code(input) do
      <<a::binary-size(5), b::binary-size(5)>> -> a <> "-" <> b
      other -> other
    end
  end

  @doc "Хеш кода для хранения и поиска — от канонического вида."
  @spec code_hash(String.t()) :: binary()
  def code_hash(code), do: hash(normalize_code(code))

  @spec hash(iodata()) :: binary()
  def hash(secret), do: :crypto.hash(:sha256, secret)

  @doc """
  HMAC-SHA256 на секрете ядра — для того, что ядро выдаёт и проверяет само (билет второго шага входа,
  Р366): подпись ключом инстанса там не нужна, а HMAC стоек и против квантового компьютера. Секрет —
  `secret_key_base`, общий для узлов кластера (Р342); ключ у каждого назначения `purpose` свой — метка
  одного назначения другому не подходит.
  """
  @spec mac(String.t(), iodata()) :: <<_::256>>
  def mac(purpose, data), do: :crypto.mac(:hmac, :sha256, purpose_key(purpose), data)

  @doc "Метка `mac/2` верна; сравнение — за постоянное время."
  @spec valid_mac?(String.t(), iodata(), binary()) :: boolean()
  def valid_mac?(purpose, data, given), do: Plug.Crypto.secure_compare(mac(purpose, data), given)

  defp purpose_key(purpose) do
    base =
      :kitsulan
      |> Application.fetch_env!(KitsulanWeb.Endpoint)
      |> Keyword.fetch!(:secret_key_base)

    :crypto.mac(:hmac, :sha256, base, "kitsulan.secret.v1\0" <> purpose)
  end
end
