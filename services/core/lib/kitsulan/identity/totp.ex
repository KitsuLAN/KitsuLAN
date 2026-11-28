defmodule Kitsulan.Identity.Totp do
  @moduledoc """
  Коды из приложения-аутентификатора (Ш5.5а, Р153): TOTP по RFC 6238 поверх HOTP (RFC 4226) — HMAC-SHA1,
  шаг 30 секунд, 6 цифр, как у Google Authenticator и любого приложения по `otpauth://`. Принимается
  код текущего шага и соседних (±1 — часы телефона спешат или отстают), но только шага новее
  последнего принятого: тот же код второй раз не проходит.

  Только алгоритм: где лежит секрет и какой шаг уже принят — `Kitsulan.Identity.SecondFactor`.
  """

  import Bitwise

  @period_s 30
  @digits 6
  @secret_bytes 20
  @window 1

  @doc "Секрет из base32 (RFC 4648, без `=`; пробелы и регистр не важны): ровно 160 бит."
  @spec decode_secret(String.t()) :: {:ok, <<_::160>>} | :error
  def decode_secret(base32) do
    normalized = base32 |> String.upcase() |> String.replace(~r/[\s=\-_.]/, "")

    case Base.decode32(normalized, padding: false) do
      {:ok, <<_::binary-size(@secret_bytes)>> = secret} -> {:ok, secret}
      _ -> :error
    end
  end

  @doc "Секрет в base32 без `=` — как его хранит ядро и показывает `otpauth://`."
  @spec encode_secret(binary()) :: String.t()
  def encode_secret(secret), do: Base.encode32(secret, padding: false)

  @doc "Шаг времени: номер 30-секундного окна от начала эпохи Unix."
  @spec step(integer()) :: integer()
  def step(unix_s), do: div(unix_s, @period_s)

  @doc "Код шага (HOTP, RFC 4226 § 5.3): `digits` цифр с ведущими нулями."
  @spec code(binary(), non_neg_integer(), pos_integer()) :: String.t()
  def code(secret, step, digits \\ @digits) do
    hmac = :crypto.mac(:hmac, :sha, secret, <<step::unsigned-big-64>>)
    offset = :binary.last(hmac) &&& 0x0F
    <<_::binary-size(^offset), value::unsigned-big-32, _::binary>> = hmac

    (value &&& 0x7FFFFFFF)
    |> rem(Integer.pow(10, digits))
    |> Integer.to_string()
    |> String.pad_leading(digits, "0")
  end

  @doc """
  Проверить набранный код: `{:ok, шаг}` — принятый шаг, его надо запомнить; `:error` — не тот код,
  не шесть цифр или шаг не новее `last_step` (`nil` — ещё ни одного).
  """
  @spec verify(binary(), String.t(), integer() | nil, integer()) :: {:ok, integer()} | :error
  def verify(secret, typed, last_step, now_s \\ System.os_time(:second)) do
    typed = String.replace(typed, ~r/[\s\-]/, "")
    current = step(now_s)

    if String.match?(typed, ~r/\A\d{#{@digits}}\z/) do
      (current - @window)..(current + @window)
      |> Enum.filter(&(last_step == nil or &1 > last_step))
      |> Enum.find(&Plug.Crypto.secure_compare(code(secret, &1), typed))
      |> case do
        nil -> :error
        step -> {:ok, step}
      end
    else
      :error
    end
  end
end
