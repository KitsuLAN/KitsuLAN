defmodule Kitsulan.Health.Sntp do
  @moduledoc """
  Запрос времени по SNTP (RFC 4330) для сверки часов (Р296). Только спрашивает — часы не трогает:
  один пакет 48 байт по UDP, ответ сервера NTP.

  Расхождение — по четырём меткам, как у NTP: `((t2 − t1) + (t3 − t4)) / 2`, где t1 — запрос ушёл,
  t2 — сервер его получил, t3 — сервер ответил, t4 — ответ пришёл. Плюс — наши часы отстают, минус —
  спешат. Задержка пути туда и обратно — `(t4 − t1) − (t3 − t2)`.

  Ответ не принимается, если он не от сервера (режим не 4), сервер сам не знает времени (слой 0 —
  «поцелуй смерти» — или признак «часы не синхронизированы») или ответ не на наш запрос (метка t1 не
  совпала).
  """

  import Bitwise

  # Секунды между эпохой NTP (1900) и Unix (1970).
  @ntp_unix_offset 2_208_988_800
  @default_port 123
  @era 0x1_0000_0000

  @type result ::
          {:ok, %{offset_ms: integer(), delay_ms: integer()}} | {:error, atom() | String.t()}

  @doc "Сверить свои часы с источником `host` или `host:port` (по умолчанию порт 123)."
  @spec query(String.t(), timeout()) :: result()
  def query(source, timeout) do
    {host, port} = address(source)

    case :gen_udp.open(0, [:binary, active: false]) do
      {:ok, socket} ->
        try do
          exchange(socket, host, port, timeout)
        after
          :gen_udp.close(socket)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp exchange(socket, host, port, timeout) do
    t1 = now_us()
    transmit = to_ntp(t1)

    with :ok <- :gen_udp.send(socket, host, port, request(transmit)),
         {:ok, {_address, _port, reply}} <- :gen_udp.recv(socket, 0, timeout) do
      reply(reply, transmit, t1, now_us())
    end
  end

  # Клиент NTP версии 4 (режим 3); метка отправки — в поле transmit, сервер вернёт её в originate.
  defp request(transmit), do: <<0::2, 4::3, 3::3, 0::8, 0::8, 0::8, 0::288, transmit::64>>

  defp reply(
         <<leap::2, _version::3, mode::3, stratum::8, _poll::8, _precision::8, _root::96,
           _reference::64, originate::64, receive::64, sent::64, _rest::binary>>,
         transmit,
         t1,
         t4
       ) do
    cond do
      mode != 4 -> {:error, "не ответ сервера"}
      stratum == 0 or stratum > 15 -> {:error, "сервер отказал"}
      leap == 3 -> {:error, "часы сервера не синхронизированы"}
      originate != transmit -> {:error, "ответ не на этот запрос"}
      true -> {:ok, measure(t1, from_ntp(receive), from_ntp(sent), t4)}
    end
  end

  defp reply(_reply, _transmit, _t1, _t4), do: {:error, "не пакет NTP"}

  defp measure(t1, t2, t3, t4) do
    %{
      offset_ms: div(t2 - t1 + (t3 - t4), 2_000),
      delay_ms: div(t4 - t1 - (t3 - t2), 1_000)
    }
  end

  defp address(source) do
    case String.split(source, ":") do
      [host, port] -> {String.to_charlist(host), String.to_integer(port)}
      _ -> {String.to_charlist(source), @default_port}
    end
  end

  defp now_us, do: System.os_time(:microsecond)

  # Время Unix в микросекундах ↔ метка NTP: 32 бита секунд с 1900 и 32 бита долей секунды.
  defp to_ntp(unix_us) do
    seconds = div(unix_us, 1_000_000) + @ntp_unix_offset
    fraction = div(rem(unix_us, 1_000_000) <<< 32, 1_000_000)
    rem(seconds, @era) <<< 32 ||| fraction
  end

  # После февраля 2036 секунды NTP идут по кругу заново: старший бит 0 — уже следующий круг (RFC 4330).
  defp from_ntp(timestamp) do
    seconds = timestamp >>> 32
    seconds = if seconds < 0x8000_0000, do: seconds + @era, else: seconds
    fraction = timestamp &&& 0xFFFF_FFFF
    (seconds - @ntp_unix_offset) * 1_000_000 + ((fraction * 1_000_000) >>> 32)
  end
end
