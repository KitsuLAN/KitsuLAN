defmodule Kitsulan.SnowflakeTest do
  # init!/1 заменяет общий генератор. Параллельный next_id/0 может остаться
  # со старым счётчиком, хотя Lease обновляет отметку уже в новом.
  use ExUnit.Case, async: false

  alias Kitsulan.Snowflake

  setup_all do
    node_id = Snowflake.node_id()
    on_exit(fn -> Snowflake.init!(node_id) end)
  end

  # Векторы контракта: те же проверяют клиент и будущие SDK.
  @vectors_path Path.expand("../../../../docs/contracts/snowflake_vectors.json", __DIR__)
  @external_resource @vectors_path
  @contract @vectors_path |> File.read!() |> JSON.decode!()

  test "эпоха и раскладка совпадают с контрактом" do
    assert Snowflake.epoch_ms() == @contract["epoch_ms"]

    assert {@contract["sign_bits"], @contract["timestamp_bits"], @contract["node_bits"],
            @contract["seq_bits"]} == {1, 41, 10, 12}
  end

  # Ключи — атомы ещё при компиляции: у карты со строковыми ключами проверщик
  # типов объединяет типы всех значений и не отличает id-строку от чисел.
  for vector <- @contract["vectors"] do
    @vector %{
      unix_ms: vector["unix_ms"],
      node: vector["node"],
      seq: vector["seq"],
      id: String.to_integer(vector["id"])
    }
    test "вектор: #{vector["name"]}" do
      %{unix_ms: unix_ms, node: node, seq: seq, id: id} = @vector

      assert Snowflake.compose(unix_ms, node, seq) == id
      assert Snowflake.parse(id) == %{unix_ms: unix_ms, node: node, seq: seq}
    end
  end

  test "время до эпохи и выход за поля не собираются" do
    epoch = Snowflake.epoch_ms()

    assert_raise FunctionClauseError, fn -> Snowflake.compose(epoch - 1, 0, 0) end
    assert_raise FunctionClauseError, fn -> Snowflake.compose(epoch, 1024, 0) end
    assert_raise FunctionClauseError, fn -> Snowflake.compose(epoch, 0, 4096) end
  end

  describe "генератор" do
    setup do
      Snowflake.init!(7)
      :ok
    end

    test "id растут строго, не нулевые, с номером узла" do
      ids = for _ <- 1..20_000, do: Snowflake.next_id()

      assert Enum.all?(ids, &(&1 > 0))
      assert ids == Enum.sort(ids)
      assert length(Enum.uniq(ids)) == length(ids)
      assert Enum.all?(ids, &(Snowflake.parse(&1).node == 7))
    end

    test "конкурентная выдача не даёт повторов" do
      ids =
        1..8
        |> Task.async_stream(fn _ -> for _ <- 1..10_000, do: Snowflake.next_id() end,
          timeout: 30_000
        )
        |> Enum.flat_map(fn {:ok, chunk} -> chunk end)

      assert MapSet.size(MapSet.new(ids)) == 80_000
    end

    test "шаг: новая миллисекунда, счётчик, часы позади — без ожидания (Р295)" do
      max = 4095
      # Часы впереди — их миллисекунда с нуля.
      assert Snowflake.step(100, 7, 105) == {105, 0}

      # Та же миллисекунда — счётчик дальше; кончился — ждать следующей.
      assert Snowflake.step(100, 7, 100) == {100, 8}
      assert Snowflake.step(100, max, 100) == :wait

      # Часы позади — с последней миллисекунды; кончился счётчик — следующая сразу.
      assert Snowflake.step(100, 7, 40) == {100, 8}
      assert Snowflake.step(100, max, 40) == {101, 0}

      # Часы до эпохи (плата без часов с батарейкой) — то же.
      assert Snowflake.step(100, max, -5_000) == {101, 0}
    end

    test "рубеж: выданные раньше — в миллисекундах до него, следующие — не раньше (Р313)" do
      # Генератор впереди часов: id подряд в одной миллисекунде.
      Snowflake.advance_past(Snowflake.compose(System.os_time(:millisecond) + 50, 0, 0))
      before = for _ <- 1..3, do: Snowflake.next_id()
      assert before |> Enum.map(&Snowflake.parse(&1).unix_ms) |> Enum.uniq() |> length() == 1

      fence = Snowflake.fence()
      later = Snowflake.next_id()

      assert Enum.all?(before, &(&1 < fence))
      assert later >= fence
      assert %{node: 0, seq: 0} = Snowflake.parse(fence)
    end

    test "неверный номер узла отвергается; 1023 — у базы (Р313)" do
      assert_raise ArgumentError, fn -> Snowflake.init!(1023) end
      assert_raise ArgumentError, fn -> Snowflake.init!(1024) end
      assert_raise ArgumentError, fn -> Snowflake.init!(-1) end
    end
  end
end
