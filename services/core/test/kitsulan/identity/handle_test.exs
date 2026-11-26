defmodule Kitsulan.Identity.HandleTest do
  use ExUnit.Case, async: true

  alias Kitsulan.Identity.Handle

  test "нормализация: без пробелов по краям и в нижнем регистре" do
    assert Handle.normalize("  Vasya.Pupkin ") == "vasya.pupkin"
  end

  test "допустимые handle" do
    for handle <- ~w(ab vasya vasya_01 v.a.s.y.a 0x7f) ++ [String.duplicate("a", 32)] do
      assert Handle.validate(handle) == :ok, handle
    end
  end

  test "недопустимые handle" do
    for handle <- [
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
      assert {:error, _} = Handle.validate(handle), handle
    end
  end
end
