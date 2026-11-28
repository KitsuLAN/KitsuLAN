defmodule Kitsulan.Identity.TotpTest do
  @moduledoc "TOTP по RFC 6238 (Ш5.5а): векторы RFC, окно ±1 шаг, без повтора."
  use ExUnit.Case, async: true

  alias Kitsulan.Identity.Totp

  # RFC 6238, приложение B: SHA-1, секрет — ASCII «12345678901234567890», 8 цифр.
  @rfc_secret "12345678901234567890"
  @rfc [
    {59, "94287082"},
    {1_111_111_109, "07081804"},
    {1_111_111_111, "14050471"},
    {1_234_567_890, "89005924"},
    {2_000_000_000, "69279037"},
    {20_000_000_000, "65353130"}
  ]

  test "векторы RFC 6238 (8 цифр) и их последние 6 цифр" do
    for {time, expected} <- @rfc do
      assert Totp.code(@rfc_secret, Totp.step(time), 8) == expected
      assert Totp.code(@rfc_secret, Totp.step(time)) == String.slice(expected, 2, 6)
    end
  end

  test "окно ±1 шаг, только шаг новее принятого, только шесть цифр" do
    now = 1_111_111_111
    step = Totp.step(now)
    code = fn s -> Totp.code(@rfc_secret, s) end

    assert Totp.verify(@rfc_secret, code.(step), nil, now) == {:ok, step}
    assert Totp.verify(@rfc_secret, code.(step - 1), nil, now) == {:ok, step - 1}
    assert Totp.verify(@rfc_secret, code.(step + 1), nil, now) == {:ok, step + 1}
    assert Totp.verify(@rfc_secret, code.(step - 2), nil, now) == :error
    assert Totp.verify(@rfc_secret, code.(step + 2), nil, now) == :error

    # Принятый шаг и раньше — нет: тот же код второй раз не проходит.
    assert Totp.verify(@rfc_secret, code.(step), step, now) == :error
    assert Totp.verify(@rfc_secret, code.(step + 1), step, now) == {:ok, step + 1}

    # Пробелы и дефис набора не важны; не цифры и не шесть — нет.
    <<a::binary-3, b::binary-3>> = code.(step)
    assert Totp.verify(@rfc_secret, a <> " " <> b, nil, now) == {:ok, step}
    assert Totp.verify(@rfc_secret, a <> "-" <> b, nil, now) == {:ok, step}
    assert Totp.verify(@rfc_secret, "12345", nil, now) == :error
    assert Totp.verify(@rfc_secret, "abcdef", nil, now) == :error
  end

  test "секрет — ровно 160 бит в base32, регистр и пробелы не важны" do
    secret = :crypto.strong_rand_bytes(20)
    encoded = Totp.encode_secret(secret)

    assert Totp.decode_secret(encoded) == {:ok, secret}
    assert Totp.decode_secret(String.downcase(encoded)) == {:ok, secret}

    spaced =
      encoded |> String.graphemes() |> Enum.chunk_every(4) |> Enum.map_join(" ", &Enum.join/1)

    assert Totp.decode_secret(spaced) == {:ok, secret}

    assert Totp.decode_secret(Totp.encode_secret(:crypto.strong_rand_bytes(10))) == :error
    assert Totp.decode_secret("не base32") == :error
  end
end
