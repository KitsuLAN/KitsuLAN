defmodule Kitsulan.ClockTest do
  @moduledoc "Р296: сверка часов по SNTP — подставные серверы времени со своим сдвигом."
  # Последний тест подменяет источники общего процесса сверки.
  use ExUnit.Case, async: false

  import Bitwise
  import ExUnit.CaptureLog

  alias Kitsulan.Clock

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

  test "процесс сверки: итог в отчёте, расхождение — предупреждение в журнал" do
    Application.put_env(:kitsulan, :time_sources, [fake_ntp(7_000)])

    # Отчёт — снова «выключено»: его видят другие тесты (`/readyz`).
    on_exit(fn ->
      Application.put_env(:kitsulan, :time_sources, [])
      send(Clock, :check)
      true = eventually(fn -> Clock.report().status == "off" end)
    end)

    log =
      capture_log(fn ->
        send(Clock, :check)
        assert eventually(fn -> Clock.report().status == "skewed" end)
      end)

    assert log =~ "Часы сервера отстают от точного времени на 7"
  end

  defp eventually(check, tries \\ 50) do
    cond do
      check.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && eventually(check, tries - 1)
    end
  end
end
