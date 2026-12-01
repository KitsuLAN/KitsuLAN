defmodule Kitsulan.Snowflake.LeaseTest do
  @moduledoc "Р295: отметка «выдано до» генератора id — перезапуск, ошибка записи, испорченный файл."
  # Перезапускает общий процесс отметки — не вместе с другими тестами.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Kitsulan.Snowflake
  alias Kitsulan.Snowflake.Lease

  setup do
    data_dir = Application.fetch_env!(:kitsulan, :data_dir)

    # Генератор и отметка — снова от настоящего времени: id остальных тестов не опережают часы.
    on_exit(fn ->
      Application.put_env(:kitsulan, :data_dir, data_dir)
      File.write!(Lease.path(data_dir), "#{System.os_time(:millisecond)}\n")
      Snowflake.init!(Application.fetch_env!(:kitsulan, :node_id))
      capture_log(fn -> restart_lease() end)
    end)

    %{data_dir: data_dir}
  end

  defp restart_lease do
    :ok = Supervisor.terminate_child(Kitsulan.Supervisor, Lease)
    Supervisor.restart_child(Kitsulan.Supervisor, Lease)
  end

  defp stored(data_dir),
    do: data_dir |> Lease.path() |> File.read!() |> String.trim() |> String.to_integer()

  test "после перезапуска — после отметки, хотя часы позади; отметка уходит за id",
       %{data_dir: data_dir} do
    ahead = System.os_time(:millisecond) + 300_000
    File.write!(Lease.path(data_dir), "#{ahead}\n")

    log = capture_log(fn -> {:ok, _} = restart_lease() end)
    assert log =~ ~r"часы отстают от выданных id на (299|300) с"

    first = Snowflake.next_id()
    assert Snowflake.parse(first).unix_ms > ahead
    assert stored(data_dir) >= Snowflake.parse(first).unix_ms + 10_000

    # Дальше — без записи, пока id не дошли до отметки.
    before = stored(data_dir)
    ids = for _ <- 1..1_000, do: Snowflake.next_id()
    assert ids == Enum.sort(ids) and hd(ids) > first
    assert stored(data_dir) == before
  end

  test "отметку не записать — id не выдаётся" do
    missing =
      Path.join(System.tmp_dir!(), "kitsulan-no-dir-#{System.unique_integer([:positive])}")

    Application.put_env(:kitsulan, :data_dir, missing)
    {:ok, _} = restart_lease()

    log =
      capture_log(fn ->
        assert_raise RuntimeError, ~r/выдано до/, fn -> Snowflake.next_id() end
      end)

    assert log =~ "не записана"
  end

  test "отметку не разобрать — процесс не стартует", %{data_dir: data_dir} do
    File.write!(Lease.path(data_dir), "вчера\n")

    capture_log(fn ->
      assert {:error, {%RuntimeError{message: message}, _}} = restart_lease()
      assert message =~ "ожидалось время Unix"
    end)
  end
end
