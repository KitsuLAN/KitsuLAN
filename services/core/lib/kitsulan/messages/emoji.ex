defmodule Kitsulan.Messages.Emoji do
  @moduledoc """
  Unicode-эмодзи реакции (Р75). Свои эмодзи сообщества (`<:name:id>`, Р292)
  проверяет `Kitsulan.Guilds.Emojis`; `:name:` и просто текст не годятся.

  Списка эмодзи Unicode ядро не держит: годится одна графема, собранная по
  правилам эмодзи, — пиктограмма с вариантом `U+FE0F`, тоном кожи или тегами
  флага, их ZWJ-последовательность, флаг из двух региональных букв, кнопка
  `#️⃣`. Так эмодзи следующих версий Unicode проходят без обновления ядра.
  Хранится строка как её прислал клиент, без приведения.
  """

  alias Kitsulan.Error

  @max_bytes 64

  @zwj 0x200D
  @vs16 0xFE0F
  @keycap 0x20E3
  @regional 0x1F1E6..0x1F1FF
  @tones 0x1F3FB..0x1F3FF
  @tags 0xE0020..0xE007F

  # Приближение свойства Extended_Pictographic сверху: блоки, где живут
  # эмодзи, и одиночные символы вне них.
  @pictographic_ranges [
    0x2194..0x21AA,
    0x231A..0x23FF,
    0x25AA..0x25FE,
    0x2600..0x27BF,
    0x2934..0x2935,
    0x2B05..0x2B55,
    0x1F000..0x1FAFF,
    0x1FC00..0x1FFFD
  ]
  @pictographic_single [0x00A9, 0x00AE, 0x203C, 0x2049, 0x2122, 0x2139, 0x24C2, 0x3030] ++
                         [0x303D, 0x3297, 0x3299]

  @spec check(String.t()) :: {:ok, String.t()} | {:error, Error.t()}
  def check(emoji) do
    if valid?(emoji),
      do: {:ok, emoji},
      else: {:error, Error.invalid("emoji", "реакция — только Unicode-эмодзи")}
  end

  @spec valid?(term()) :: boolean()
  def valid?(emoji) when is_binary(emoji) and byte_size(emoji) in 1..@max_bytes do
    String.valid?(emoji) and match?([_], String.graphemes(emoji)) and
      shape?(String.to_charlist(emoji))
  end

  def valid?(_emoji), do: false

  # Кнопка: цифра, # или * с `U+20E3`.
  defp shape?([base | rest]) when base in ?0..?9 or base in [?#, ?*],
    do: rest in [[@keycap], [@vs16, @keycap]]

  # Флаг страны: две региональные буквы.
  defp shape?([a, b]) when a in @regional and b in @regional, do: true

  defp shape?(codepoints) do
    codepoints
    |> split_zwj([[]])
    |> Enum.all?(&element?/1)
  end

  defp split_zwj([], acc), do: Enum.reverse(Enum.map(acc, &Enum.reverse/1))
  defp split_zwj([@zwj | rest], acc), do: split_zwj(rest, [[] | acc])
  defp split_zwj([cp | rest], [current | acc]), do: split_zwj(rest, [[cp | current] | acc])

  # Пиктограмма и её модификаторы: вариант, тон кожи, теги флага.
  defp element?([base | modifiers]) do
    pictographic?(base) and
      Enum.all?(modifiers, &(&1 == @vs16 or &1 in @tones or &1 in @tags))
  end

  defp element?([]), do: false

  defp pictographic?(cp) when cp in @regional or cp in @tones, do: false

  defp pictographic?(cp),
    do: cp in @pictographic_single or Enum.any?(@pictographic_ranges, &(cp in &1))
end
