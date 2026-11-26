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
end
