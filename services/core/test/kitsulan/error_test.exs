defmodule Kitsulan.ErrorTest do
  @moduledoc "Ошибка домена: проверки при создании, каталоги причин, ошибки `Ecto.Changeset`."
  use ExUnit.Case, async: true

  alias Kitsulan.Error
  alias Kitsulan.Error.Violation

  # Схема без таблицы — только для проверок changeset.
  defmodule Form do
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field :name, :string
      field :age, :integer

      embeds_many :items, Item, primary_key: false do
        field :title, :string
      end
    end
  end

  test "каталоги причин совпадают с контрактом (common.proto)" do
    proto = fn module, prefix ->
      for {atom, value} <- module.mapping(), value != 0, into: MapSet.new() do
        atom |> Atom.to_string() |> String.replace_prefix(prefix, "") |> String.downcase()
      end
    end

    domain = fn list -> MapSet.new(list, &Atom.to_string/1) end

    assert domain.(Error.reasons()) == proto.(Kitsulan.Common.V1.ErrorReason, "ERROR_REASON_")

    assert domain.(Error.field_reasons()) ==
             proto.(Kitsulan.Common.V1.FieldReason, "FIELD_REASON_")
  end

  test "в исходниках ядра — только причины из каталогов" do
    known = MapSet.new(Error.reasons() ++ Error.field_reasons(), &Atom.to_string/1)

    unknown =
      for path <- Path.wildcard("lib/**/*.ex"),
          [_, reason] <- Regex.scan(~r/reason: :([a-z_]+)/, File.read!(path)),
          reason not in known,
          do: "#{path}: :#{reason}"

    assert unknown == []
  end

  test "при создании: неизвестный код, неизвестная причина, нет обязательной причины" do
    # Литерал поймал бы уже компилятор (типы охраны `new/3`) — код из переменной.
    teapot = Enum.random([:teapot])
    assert_raise FunctionClauseError, fn -> Error.new(teapot, "чайник") end

    assert_raise ArgumentError, ~r/неизвестная причина/, fn ->
      Error.new(:internal, "x", reason: :nope)
    end

    assert_raise ArgumentError, ~r/нужна причина/, fn ->
      Error.new(:failed_precondition, "выключено")
    end

    assert_raise ArgumentError, ~r/неизвестная причина/, fn ->
      Error.invalid("name", "x", reason: :nope)
    end

    # Причина не обязательна там, где код сам всё говорит.
    assert %Error{reason: nil} = Error.new(:not_found, "нет")
  end

  test "значения причин и нарушений — строки; пары {поле, описание} — нарушения" do
    error =
      Error.new(:limit_exceeded, "длинно",
        reason: :message_too_long,
        params: %{max: 4000},
        field_violations: [{"content", "длинно"}]
      )

    assert error.params == %{"max" => "4000"}

    assert [%Violation{field: "content", description: "длинно", reason: nil, params: %{}}] =
             error.field_violations

    assert %Error{
             field_violations: [
               %Violation{reason: :too_long, params: %{"max" => "64", "unit" => "chars"}}
             ]
           } =
             Error.invalid("display_name", "длинно",
               reason: :too_long,
               params: %{max: 64, unit: :chars}
             )
  end

  test "ошибки changeset: поля, вложенные списки с номером, причины из меток Ecto" do
    changeset =
      %Form{}
      |> Ecto.Changeset.cast(%{"age" => -1, "items" => [%{"title" => "ok"}, %{"title" => ""}]}, [
        :name,
        :age
      ])
      |> Ecto.Changeset.cast_embed(:items,
        with: fn item, attrs ->
          item
          |> Ecto.Changeset.cast(attrs, [:title])
          |> Ecto.Changeset.validate_required([:title], message: "нужно название")
        end
      )
      |> Ecto.Changeset.validate_required([:name], message: "нужно имя")
      |> Ecto.Changeset.validate_number(:age,
        greater_than_or_equal_to: 0,
        message: "не меньше %{number}"
      )

    error = Error.from_changeset(changeset)
    assert error.code == :invalid_argument

    violations = Map.new(error.field_violations, &{&1.field, &1})
    assert %{reason: :required, description: "нужно имя"} = violations["name"]

    assert %{reason: :out_of_range, description: "не меньше 0", params: %{"min" => "0"}} =
             violations["age"]

    assert %{reason: :required, description: "нужно название"} = violations["items.1.title"]
    refute Map.has_key?(violations, "items.0.title")
  end

  test "только уникальность — ALREADY_EXISTS, с причиной ошибки целиком" do
    changeset =
      %Form{}
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.add_error(:name, "имя занято", constraint: :unique, constraint_name: "x")

    assert %Error{
             code: :already_exists,
             reason: :username_taken,
             message: "имя занято",
             field_violations: [%Violation{field: "name", reason: :taken}]
           } = Error.from_changeset(changeset, reason: :username_taken)

    assert_raise ArgumentError, ~r/нужна причина/, fn -> Error.from_changeset(changeset) end
  end
end
