defmodule Kitsulan.BadgeImage do
  @moduledoc "Проверка контейнера и размеров значка до публикации. Только растровые PNG и WebP."

  def mime(<<137, "PNG", 13, 10, 26, 10, 13::32, "IHDR", w::32, h::32, _::binary>> = png)
      when w in 1..512 and h in 1..512 do
    <<_::64, chunks::binary>> = png
    if png?(chunks, false), do: "image/png"
  end

  def mime(<<"RIFF", n::little-32, "WEBP", chunks::binary>>) when byte_size(chunks) + 4 == n do
    if webp?(chunks, false), do: "image/webp"
  end

  def mime(_), do: nil

  defp png?(<<n::32, kind::binary-size(4), body::binary-size(n), crc::32, rest::binary>>, pixels) do
    cond do
      :erlang.crc32([kind, body]) != crc -> false
      kind == "IEND" -> pixels and n == 0 and rest == ""
      kind == "acTL" -> false
      true -> png?(rest, pixels or (kind == "IDAT" and n > 0))
    end
  end

  defp png?(_, _), do: false

  defp webp?("", pixels), do: pixels

  defp webp?(<<type::binary-size(4), n::little-32, data::binary-size(n), rest::binary>>, pixels) do
    padding = rem(n, 2)

    with <<_::binary-size(^padding), tail::binary>> <- rest do
      case {type, data} do
        {"VP8X", <<_::32, w::little-24, h::little-24>>} when w < 512 and h < 512 ->
          webp?(tail, pixels)

        {"VP8L", <<47, bits::little-32, _::binary>>} ->
          Bitwise.band(bits, 0x3FFF) < 512 and Bitwise.band(Bitwise.bsr(bits, 14), 0x3FFF) < 512 and
            webp?(tail, true)

        {"VP8 ", <<_::24, 157, 1, 42, w::little-16, h::little-16, _::binary>>}
        when w in 1..512 and h in 1..512 ->
          webp?(tail, true)

        {k, _} when k in ["ALPH", "ICCP", "EXIF", "XMP "] ->
          webp?(tail, pixels)

        _ ->
          false
      end
    else
      _ -> false
    end
  end

  defp webp?(_, _), do: false
end
