defmodule Kitsulan.SecretTest do
  use ExUnit.Case, async: true

  alias Kitsulan.Secret

  test "код: XXXXX-XXXXX из алфавита Crockford" do
    for _ <- 1..200 do
      assert Secret.code() =~ ~r/\A[0-9A-HJKMNP-TV-Z]{5}-[0-9A-HJKMNP-TV-Z]{5}\z/
    end
  end

  test "код набирается как угодно: регистр, пробелы, дефис, I/L/O" do
    code = Secret.code()
    typed = code |> String.downcase() |> String.replace("-", " ")

    assert Secret.code_hash(typed) == Secret.code_hash(code)
    assert Secret.normalize_code("ilo-ab") == "110AB"
  end

  test "токен сессии: приставка и 256 бит" do
    "kls_" <> body = Secret.token()
    assert byte_size(Base.url_decode64!(body, padding: false)) == 32
  end

  test "HMAC на секрете ядра: свой ключ у назначения, метка не подделывается" do
    mac = Secret.mac("login-ticket.v2", "данные")
    assert byte_size(mac) == 32
    assert Secret.valid_mac?("login-ticket.v2", "данные", mac)

    # Ключ — не сам секрет и у каждого назначения свой.
    base = Application.fetch_env!(:kitsulan, KitsulanWeb.Endpoint)[:secret_key_base]
    refute mac == :crypto.mac(:hmac, :sha256, base, "данные")
    refute Secret.valid_mac?("другое", "данные", mac)

    refute Secret.valid_mac?("login-ticket.v2", "данные!", mac)
    refute Secret.valid_mac?("login-ticket.v2", "данные", binary_part(mac, 0, 31))
    refute Secret.valid_mac?("login-ticket.v2", "данные", "")
  end
end
