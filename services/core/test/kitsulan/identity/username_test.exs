defmodule Kitsulan.Identity.UsernameTest do
  use ExUnit.Case, async: true

  alias Kitsulan.Identity.Username

  test "нормализация: без пробелов по краям и в нижнем регистре" do
    assert Username.normalize("  Vasya.Pupkin ") == "vasya.pupkin"
  end

  test "допустимые имена" do
    for username <- ~w(ab vasya vasya_01 v.a.s.y.a 0x7f) ++ [String.duplicate("a", 32)] do
      assert Username.validate(username) == :ok, username
    end
  end

  test "недопустимые имена" do
    for username <- [
          "a",
          String.duplicate("a", 33),
          "вася",
          "vаsya",
          "va sya",
          "vasya!",
          ".vasya",
          "vasya.",
          "va..sya",
          "everyone",
          "here"
        ] do
      assert {:error, _text, _reason, _params} = Username.validate(username), username
    end
  end
end
