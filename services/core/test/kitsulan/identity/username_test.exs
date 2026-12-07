defmodule Kitsulan.Identity.UsernameTest do
  use Kitsulan.DataCase, async: true

  alias Kitsulan.Identity.Username

  # Общие случаи ядра, базы и клиента (Р370).
  @cases "test/fixtures/username_cases.json" |> File.read!() |> JSON.decode!()

  test "нормализация: без пробелов по краям и в нижнем регистре" do
    assert Username.normalize("  Vasya.Pupkin ") == "vasya.pupkin"
  end

  test "допустимые имена" do
    for username <- @cases["valid"] do
      assert Username.validate(username) == :ok, username
    end
  end

  test "недопустимые имена" do
    for username <- @cases["invalid"] ++ ["Vasya", "everyone", "here", "system", "kitsulan"] do
      assert {:error, _text, _reason, _params} = Username.validate(username), username
    end
  end

  test "разделители не по месту — своя причина и текст" do
    for username <- ~w(____ _a a_ a__b .a a. a..b a._b) do
      assert {:error, "Имя пользователя: «.» и «_» — только между буквами и цифрами", :bad_format,
              %{}} = Username.validate(username),
             username
    end
  end

  describe "CHECK базы — то же правило в обход ядра" do
    defp insert(username) do
      Repo.query(
        "INSERT INTO users (id, username, inserted_at, updated_at) VALUES ($1, $2, now(), now())",
        [System.unique_integer([:positive]), username]
      )
    end

    test "допустимые имена база принимает" do
      for username <- @cases["valid"] do
        assert {:ok, _} = insert(username), username
      end

      assert {:ok, _} = insert("deleted-#{System.unique_integer([:positive])}")
    end

    test "недопустимые имена база отвергает" do
      for username <- @cases["invalid"] do
        assert {:error, %Postgrex.Error{postgres: %{constraint: "username_form"}}} =
                 Repo.transaction(fn ->
                   {:error, error} = insert(username)
                   Repo.rollback(error)
                 end),
               username
      end
    end
  end
end
