defmodule Kitsulan.HealthTest do
  @moduledoc """
  Р296, Р297: состояние сервера — сверка часов по SNTP на подставных серверах времени, место на
  диске, состояние бэкапа, предупреждения в журнал.
  """
  # Проверки подменяют источники общего процесса сверки часов.
  use ExUnit.Case, async: false

  import Bitwise
  import ExUnit.CaptureLog

  alias Kitsulan.Health
  alias Kitsulan.Health.{Backup, Clock, Disk}

  @ntp_unix_offset 2_208_988_800

  # Подставной сервер NTP на 127.0.0.1: отвечает временем со сдвигом `shift_ms`. `opts`:
  # `stratum`, `leap`, `wrong_origin` — испорченные ответы.
  defp fake_ntp(shift_ms, opts \\ []) do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(socket)
    pid = spawn_link(fn -> serve(socket, shift_ms, opts) end)
    :ok = :gen_udp.controlling_process(socket, pid)
    "127.0.0.1:#{port}"
  end

  defp serve(socket, shift_ms, opts) do
    {:ok, {address, port, <<_head::binary-size(40), transmit::binary-size(8)>>}} =
      :gen_udp.recv(socket, 0)

    now = ntp(System.os_time(:microsecond) + shift_ms * 1_000)
    originate = if opts[:wrong_origin], do: <<1::64>>, else: transmit
    leap = Keyword.get(opts, :leap, 0)
    stratum = Keyword.get(opts, :stratum, 2)

    reply =
      <<leap::2, 4::3, 4::3, stratum::8, 0::8, 0::8, 0::96, now::64, originate::binary, now::64,
        now::64>>

    :ok = :gen_udp.send(socket, address, port, reply)
    serve(socket, shift_ms, opts)
  end

  defp ntp(unix_us) do
    seconds = div(unix_us, 1_000_000) + @ntp_unix_offset
    (seconds &&& 0xFFFF_FFFF) <<< 32 ||| div(rem(unix_us, 1_000_000) <<< 32, 1_000_000)
  end

  # Порт, на котором никто не слушает.
  defp silent do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(socket)
    :gen_udp.close(socket)
    "127.0.0.1:#{port}"
  end

  test "часы верны — ok, расхождение около нуля" do
    report = Clock.measure([fake_ntp(0), fake_ntp(0), fake_ntp(0)], 500)
    assert report.status == "ok"
    assert abs(report.offset_ms) < 200
    assert length(report.sources) == 3 and is_binary(report.checked_at)
  end

  test "часы отстают на 5 с — skewed и знак: плюс — отстают" do
    report = Clock.measure([fake_ntp(5_000), fake_ntp(5_000), fake_ntp(5_000)], 500)
    assert report.status == "skewed"
    assert_in_delta report.offset_ms, 5_000, 200

    assert Clock.measure([fake_ntp(-3_000)], 500).offset_ms < -2_800
  end

  test "один врущий источник из трёх медиану не сдвигает" do
    report = Clock.measure([fake_ntp(0), fake_ntp(3_600_000), fake_ntp(10)], 500)
    assert report.status == "ok"
    assert abs(report.offset_ms) < 200
    assert Enum.any?(report.sources, &(&1.offset_ms > 3_500_000))
  end

  test "никто не ответил — unknown; негодные ответы не в счёт" do
    sources = [
      silent(),
      fake_ntp(0, stratum: 0),
      fake_ntp(0, leap: 3),
      fake_ntp(0, wrong_origin: true)
    ]

    report = Clock.measure(sources, 300)
    assert %{status: "unknown", offset_ms: nil} = report
    assert Enum.all?(report.sources, &Map.has_key?(&1, :error))

    assert Enum.map(tl(report.sources), & &1.error) ==
             ["сервер отказал", "часы сервера не синхронизированы", "ответ не на этот запрос"]
  end

  test "источников нет — off" do
    assert %{status: "off", sources: []} = Clock.measure([])
  end

  describe "процесс проверки" do
    setup do
      # Отчёт часов — снова «выключено»: его видят другие тесты (`/readyz`).
      on_exit(fn ->
        Application.put_env(:kitsulan, :time_sources, [])
        %{status: "off"} = Health.check_now(:clock)
      end)
    end

    test "итог — в общем отчёте; предупреждение — раз на статус, а не на каждую проверку" do
      Application.put_env(:kitsulan, :time_sources, [fake_ntp(7_000)])

      log =
        capture_log(fn ->
          assert %{status: "skewed"} = Health.check_now(:clock)
          assert %{status: "skewed"} = Health.check_now(:clock)
        end)

      assert Health.report(:clock).status == "skewed"
      assert Health.report() |> Map.keys() |> Enum.sort() == [:backup, :clock, :disk, :files]
      assert [_one] = Regex.scan(~r/Часы сервера отстают от точного времени на 7/, log)

      # Статус сменился и вернулся — снова предупреждение.
      Application.put_env(:kitsulan, :time_sources, [fake_ntp(0)])

      log =
        capture_log(fn ->
          assert %{status: "ok"} = Health.check_now(:clock)
          Application.put_env(:kitsulan, :time_sources, [fake_ntp(-4_000)])
          assert %{status: "skewed"} = Health.check_now(:clock)
        end)

      assert log =~ "Часы сервера спешат"
    end
  end

  describe "место на диске" do
    test "вывод df: Linux и macOS" do
      linux = """
      Filesystem     1024-blocks      Used Available Capacity Mounted on
      /dev/sda1        102400000  92000000  10400000      90% /data
      """

      macos = """
      Filesystem   1024-blocks      Used Available Capacity  Mounted on
      /dev/disk3s5   971350180 712093940 241040692    75%    /System/Volumes/Data
      """

      assert Disk.parse_df(linux) == {:ok, 102_400_000 * 1024, 10_400_000 * 1024}
      assert Disk.parse_df(macos) == {:ok, 971_350_180 * 1024, 241_040_692 * 1024}
      assert Disk.parse_df("df: /nope: No such file") == :error
    end

    test "мало — меньше 10% или меньше 1 ГиБ" do
      gib = 1024 * 1024 * 1024
      assert Disk.status(100 * gib, 20 * gib) == "ok"
      assert Disk.status(100 * gib, 9 * gib) == "low"
      assert Disk.status(5 * gib, gib - 1) == "low"
      assert Disk.status(2 * gib, div(gib * 3, 2)) == "ok"
    end

    test "на настоящем диске — числа и статус" do
      report = Disk.measure(System.tmp_dir!())
      assert report.status in ["ok", "low"]
      assert report.total_bytes > report.free_bytes and report.free_bytes > 0

      assert %{status: "unknown"} = Disk.measure("/нет/такого/каталога")
    end
  end

  describe "состояние бэкапа" do
    @now ~U[2026-12-01 12:00:00Z]

    defp ok_backup(at), do: %{"status" => "ok", "at" => at, "last_ok_at" => at}

    test "файлов нет — off; расписание без бэкапа — unknown, а через два интервала — stale" do
      assert %{status: "off"} = Backup.evaluate(%{}, @now)

      schedule = %{"at" => "2026-12-01T11:00:00Z", "interval_hours" => "6"}

      assert %{status: "unknown", interval_hours: 6} =
               Backup.evaluate(%{"schedule" => schedule}, @now)

      old = %{schedule | "at" => "2026-11-30T23:00:00Z"}
      assert %{status: "stale"} = Backup.evaluate(%{"schedule" => old}, @now)
    end

    test "удачный и свежий — ok; старше двух интервалов — stale" do
      events = %{
        "schedule" => %{"at" => "2026-11-20T00:00:00Z", "interval_hours" => "24"},
        "backup" => ok_backup("2026-12-01T03:00:00Z"),
        "check" => %{"status" => "ok", "at" => "2026-12-01T03:05:00Z"}
      }

      assert %{status: "ok", last_backup_at: "2026-12-01T03:00:00Z"} =
               Backup.evaluate(events, @now)

      stale = %{events | "backup" => ok_backup("2026-11-28T03:00:00Z")}
      assert %{status: "stale"} = Backup.evaluate(stale, @now)
    end

    test "не удался бэкап или проверка — failed с тем, что именно" do
      backup = %{
        "status" => "failed",
        "at" => "2026-12-01T03:00:00Z",
        "step" => "pg_dump",
        "last_ok_at" => "2026-11-30T03:00:00Z"
      }

      assert %{
               status: "failed",
               problem: "не удался шаг pg_dump",
               last_backup_at: "2026-11-30T03:00:00Z"
             } =
               Backup.evaluate(%{"backup" => backup}, @now)

      events = %{
        "backup" => ok_backup("2026-12-01T03:00:00Z"),
        "restore-check" => %{
          "status" => "failed",
          "at" => "2026-12-01T03:10:00Z",
          "step" => "pg_restore"
        }
      }

      assert %{status: "failed", problem: "пробное восстановление не удалось, шаг pg_restore"} =
               Backup.evaluate(events, @now)

      report = Backup.evaluate(%{"backup" => backup}, @now)
      assert Backup.warning(report) =~ "Бэкап: не удался шаг pg_dump"
    end

    test "файлы службы бэкапа читаются из каталога" do
      dir =
        Path.join(
          System.tmp_dir!(),
          "kitsulan-backup-status-#{System.unique_integer([:positive])}"
        )

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      File.write!(
        Path.join(dir, "backup"),
        "status=ok\nat=2026-12-01T03:00:00Z\nstep=\nlast_ok_at=2026-12-01T03:00:00Z\n"
      )

      File.write!(
        Path.join(dir, "schedule"),
        "status=started\nat=2026-12-01T00:00:00Z\ninterval_hours=24\n"
      )

      assert %{
               "backup" => %{"status" => "ok", "step" => ""},
               "schedule" => %{"interval_hours" => "24"}
             } =
               Backup.read(dir)

      assert %{status: "ok"} = dir |> Backup.read() |> Backup.evaluate(@now)
    end
  end
end
